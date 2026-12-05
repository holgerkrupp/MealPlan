import Foundation
import SwiftData
import Testing
@testable import MealPlan

/// #184: a Chefkoch refresh produced amount/unit fragments ("125 g", "2 EL")
/// instead of ingredients, and those fragments could replace saved rows and
/// create catalogue ingredients. Fixture-driven; no network.
@Suite(.serialized)
@MainActor
struct ChefkochIngredientIntegrityTests {
    private let bologneseURL = URL(string: "https://www.chefkoch.de/rezepte/772011180069862/Die-echte-Sauce-Bolognese.html")!

    /// The 13 source entries, in source order, across the three groups
    /// (Soffritto, Sugo, Außerdem) — the same text Chefkoch's JSON-LD lists.
    private let bologneseLines = [
        "125 g Butter",
        "2 EL Olivenöl",
        "2 große Zwiebel(n) (ca. 300–350 g)",
        "3 Möhre(n) (ca. 250–300 g)",
        "3 Stange/n Staudensellerie (ca. 150–200 g)",
        "1 kg Rinderhackfleisch",
        "1 Schuss Weißwein",
        "500 ml Milch (ca. 250 - 500 ml (abhängig von der Saucenmenge))",
        "600 ml Tomaten, geschälte (aus der Dose)",
        "3 Knoblauchzehe(n) (in Scheiben geschnitten)",
        "3 Stück(e) Peperoncini (zerstampft)",
        "Meersalz und Pfeffer (schwarzer)",
        "600 g Spaghetti",
    ]

    /// What the old two-cell parser produced from the three-cell rows.
    private let unitOnlyLines = [
        "125 g", "2 EL", "2 große", "3 Stange/n", "1 kg",
        "1 Schuss", "500 ml", "600 ml", "3 Stück(e)", "600 g",
    ]

    private func fixture(_ name: String) throws -> String {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appending(path: "Fixtures/Chefkoch/\(name)")
        return try String(contentsOf: url, encoding: .utf8)
    }

    private var offlineParser: RecipeSchemaParser {
        RecipeSchemaParser(aiExtractor: FixedRecipeAIExtractor(availability: .unavailable, result: nil), loadImage: false)
    }

    // MARK: - Site extraction

    @Test func currentThreeColumnChefkochRowsKeepEveryIngredient() throws {
        let html = try fixture("bolognese-three-column.html")
        let recipe = try #require(RecipeSchemaParser().parseChefkoch(html: html, sourceURL: bologneseURL))

        #expect(recipe.ingredientLines == bologneseLines)
        #expect(recipe.ingredientLines.allSatisfy { !$0.contains("Für ") && !$0.contains("Außerdem") })
        #expect(recipe.servings == 6)
        #expect(recipe.yieldUnitRaw == "servings")
        #expect(recipe.needsReview == false)
        #expect(recipe.ingredientValidation.status == .valid)
    }

    @Test func bologneseExtractionIsGoodWithSourceYield() async throws {
        let html = try fixture("bolognese-three-column.html")
        let result = try await offlineParser.importExtraction(fromHTML: html, sourceURL: bologneseURL)

        #expect(result.outcome == .good)
        #expect(result.recipe.ingredientLines == bologneseLines)
        #expect(result.recipe.servings == 6)
        #expect(result.ingredientValidation.isSafeReplacement)
        #expect(result.fieldQuality[.ingredients, default: 0] >= 0.5)
    }

    @Test func bologneseLinesParseIntoNamesQuantitiesAndNotes() throws {
        let parsed = bologneseLines.map(GermanUnitParser.parse)

        #expect(parsed[0].name == "Butter")
        #expect(parsed[0].quantity == Quantity(value: 125, dimension: .mass))
        // Carrot and garlic have an amount but no unit.
        #expect(parsed[3].name == "Möhre")
        #expect(parsed[3].quantity == Quantity(value: 3, dimension: .count))
        #expect(parsed[3].displayUnit == nil)
        #expect(parsed[3].note == "ca. 250–300 g")
        #expect(parsed[9].name == "Knoblauchzehe")
        #expect(parsed[9].quantity == Quantity(value: 3, dimension: .count))
        #expect(parsed[9].note == "in Scheiben geschnitten")
        // Plural spellings never leave a stray "n" or "e" note.
        #expect(parsed[2].note == "ca. 300–350 g")
        #expect(parsed[4].name == "Staudensellerie")
        #expect(parsed[4].displayUnit == "Stange")
        #expect(parsed[10].name == "Peperoncini")
        #expect(parsed[10].displayUnit == "Stück")
        #expect(parsed[10].note == "zerstampft")
        #expect(parsed[7].name == "Milch")
        #expect(parsed[7].note == "ca. 250 - 500 ml (abhängig von der Saucenmenge)")
        // Seasoning without an amount stays a named ingredient.
        #expect(parsed[11].name == "Meersalz und Pfeffer")
        #expect(parsed[11].quantity == nil)
        #expect(bologneseLines.allSatisfy(GermanUnitParser.hasIngredientName))
    }

    @Test func bologneseScalesFromSixToThreeServings() {
        let factor = ServingScaler(baseServings: 6, targetServings: 3, system: .metric, roundsAmounts: false).factor
        func scaled(_ line: String) -> Double? {
            GermanUnitParser.parse(line).quantity?.scaled(by: factor).value
        }
        #expect(factor == 0.5)
        #expect(scaled(bologneseLines[0]) == 62.5)    // Butter, g
        #expect(scaled(bologneseLines[5]) == 500)     // Rinderhack, 1 kg → g
        #expect(scaled(bologneseLines[7]) == 250)     // Milch, ml
        #expect(scaled(bologneseLines[12]) == 300)    // Spaghetti, g
        #expect(scaled(bologneseLines[3]) == 1.5)     // Möhren, count
        #expect(scaled(bologneseLines[11]) == nil)    // Salz und Pfeffer
    }

    @Test func legacyTwoColumnRowsAndNameOnlyRowsStillWork() {
        let html = """
        <html><head><title>Kartoffelsuppe</title></head><body>
          <table class="ds-ingredients-table">
            <thead><tr><th colspan="2"><h3>Für die Suppe:</h3></th></tr></thead>
            <tbody>
              <tr class="ds-ingredients-table__tr"><td class="td-left"><span>1&nbsp;kg</span></td><td class="td-right"><span><a href="/x">Kartoffeln</a></span></td></tr>
              <tr class="ds-ingredients-table__tr"><td class="td-left"></td><td class="td-right"><span>Salz</span></td></tr>
            </tbody>
          </table>
          <span data-testid="recipe-instruction">Kochen.</span>
        </body></html>
        """
        let recipe = RecipeSchemaParser().parseChefkoch(html: html, sourceURL: bologneseURL)
        #expect(recipe?.ingredientLines == ["1 kg Kartoffeln", "Salz"])
        #expect(recipe?.needsReview == false)
    }

    @Test func imageCellAltTextAndNestedMarkupNeverBecomeIngredientText() {
        let row = """
        <td class="ds-ingredients-table__td ds-ingredients-table__td--image"><img src="x.png" alt="Butter Foto"></td>
        <td class="ds-ingredients-table__td ds-ingredients-table__td--first"><!-- note --><div>125<!--[-->&nbsp;g<!--]--></div></td>
        <td class="ds-ingredients-table__td"><div class="ds-ingredients-table__ingredient"><span class="ds-ingredients-table__ingredient-name"><a class="ds-ingredients-table__ingredient-link" href="/butter">Butter</a></span><span class="ds-ingredients-table__ingredient-properties">weich</span></div></td>
        """
        #expect(RecipeSchemaParser.chefkochIngredientLine(row) == "125 g Butter (weich)")

        let imageOnlyFirstCell = #"<td><img src="x.png" alt="Zwiebel"></td><td><div>2</div></td><td><span class="ds-ingredients-table__ingredient-name">Zwiebeln</span></td>"#
        #expect(RecipeSchemaParser.chefkochIngredientLine(imageOnlyFirstCell) == "2 Zwiebeln")
    }

    @Test func malformedChefkochRowsFallBackToValidStructuredData() async throws {
        // Site rows the parser can no longer name (image | amount only), as
        // in the reported refresh, next to a complete JSON-LD list.
        let rows = ["125 g", "2 EL", "3"].map {
            #"<tr class="ds-ingredients-table__tr"><td class="ds-ingredients-table__td--image"><img src="x.png" alt=""></td><td class="ds-ingredients-table__td--first"><div>\#($0)</div></td></tr>"#
        }.joined()
        let html = """
        <html><head><title>Die echte Sauce Bolognese von tillek</title>
        <script type="application/ld+json">{"@type":"Recipe","name":"Die echte Sauce Bolognese von tillek",
          "recipeYield":"6 Portionen","recipeIngredient":["125 g Butter","2 EL Olivenöl","3 Möhre(n)"],
          "recipeInstructions":"Soffritto langsam garen."}</script></head><body>
          <table class="ds-ingredients-table"><tbody>\(rows)</tbody></table>
          <span data-testid="recipe-instruction">Soffritto langsam garen.</span>
        </body></html>
        """
        let chefkoch = try #require(RecipeSchemaParser().parseChefkoch(html: html, sourceURL: bologneseURL))
        #expect(chefkoch.ingredientValidation.status == .invalid)
        #expect(chefkoch.needsReview)

        let result = try await offlineParser.importExtraction(fromHTML: html, sourceURL: bologneseURL)
        #expect(result.recipe.ingredientLines == ["125 g Butter", "2 EL Olivenöl", "3 Möhre(n)"])
        #expect(result.recipe.servings == 6)
        #expect(result.ingredientValidation.isSafeReplacement)
    }

    // MARK: - Validation and assessment

    @Test func unitAndNumberOnlyLinesAreInvalidButNamedLinesAreValid() {
        for line in unitOnlyLines + ["3", "1/2", "1,5", "½", "EL", "Prise", "nach Belieben", "2 large", "1 Dose (400 g)"] {
            #expect(GermanUnitParser.validity(of: line) == .missingName, "\(line)")
        }
        for line in ["Salz", "Salz und Pfeffer", "3 Eier", "Prise Salz", "1 Bund Petersilie",
                     "Öl zum Braten", "2 große Zwiebeln", "1 medium onion", "Tomaten, geschälte", "Ei"] {
            #expect(GermanUnitParser.validity(of: line) == .valid, "\(line)")
        }
        #expect(GermanUnitParser.validity(of: "  ") == .empty)
        #expect(GermanUnitParser.validate(unitOnlyLines).status == .invalid)
        #expect(GermanUnitParser.validate(["125 g Butter", "2 EL"]).status == .incomplete)
        // The lenient parser keeps its free-text fallback for other callers.
        #expect(GermanUnitParser.parse("125 g").name == "125 g")
    }

    @Test func unitOnlyListIsNeverAssessedGoodOrPreselected() throws {
        var recipe = ImportedRecipe(name: "Die echte Sauce Bolognese von tillek", sourceURL: bologneseURL)
        recipe.ingredientLines = unitOnlyLines
        recipe.instructions = "Soffritto langsam garen, dann Hackfleisch anbraten."
        recipe.needsReview = false
        let result = RecipeExtractionResult(recipe: recipe)

        #expect(result.outcome != .good)
        #expect(result.fieldQuality[.ingredients, default: 1] == 0)
        #expect(result.ingredientValidation.status == .invalid)
        #expect(result.recipe.ingredientLines == unitOnlyLines) // still reviewable
        #expect(!result.warnings.isEmpty)

        let (container, directory) = try makeTestModelContainer()
        defer { try? FileManager.default.removeItem(at: directory) }
        let dish = Dish(name: "")
        container.mainContext.insert(dish)
        #expect(DishBuilder.RefreshSelection.conservative(for: dish, result: result).ingredients == false)
    }

    @Test func mixedNamedAndUnnamedLinesWarnAboutIncompleteness() {
        var recipe = ImportedRecipe(name: "Bolognese", sourceURL: bologneseURL)
        recipe.ingredientLines = ["125 g Butter", "2 EL Olivenöl", "1 kg", "500 ml"]
        recipe.instructions = "Alles langsam garen und abschmecken."
        recipe.needsReview = false
        let result = RecipeExtractionResult(recipe: recipe)

        #expect(result.outcome == .partial)
        #expect(result.ingredientValidation.status == .incomplete)
        #expect(result.fieldQuality[.ingredients, default: 1] < 0.5)
        #expect(result.warnings.contains { $0.contains("2") })
        #expect(result.recipe.needsReview)
    }

    @Test func unavailableOrUngroundedAICannotMakeFragmentsSafe() async throws {
        let rows = unitOnlyLines.map {
            #"<tr class="ds-ingredients-table__tr"><td><img src="x.png" alt=""></td><td><div>\#($0)</div></td></tr>"#
        }.joined()
        let html = """
        <html><head><title>Bolognese</title></head><body>
          <table class="ds-ingredients-table"><tbody>\(rows)</tbody></table>
          <span data-testid="recipe-instruction">Soffritto langsam garen.</span>
        </body></html>
        """
        let unavailable = try await offlineParser.importExtraction(fromHTML: html, sourceURL: bologneseURL)
        #expect(unavailable.outcome != .good)
        #expect(!unavailable.ingredientValidation.isSafeReplacement)

        // A model that echoes the grounded fragments still yields no names.
        let echoing = FixedRecipeAIExtractor(availability: .available, result: .init(
            ingredients: unitOnlyLines.map { RecipeAIField(value: $0, evidence: [$0]) }
        ))
        let recovered = try await RecipeSchemaParser(aiExtractor: echoing, loadImage: false)
            .importExtraction(fromHTML: html, sourceURL: bologneseURL)
        #expect(recovered.outcome != .good)
        #expect(!recovered.ingredientValidation.isSafeReplacement)
        #expect(!recovered.recipe.aiDerivedFields.contains(.ingredients))
    }

    // MARK: - Persistence boundary

    private func makeStore() throws -> (ModelContainer, ModelContext, Household, URL) {
        let (container, directory) = try makeTestModelContainer()
        let context = container.mainContext
        let household = Household(name: "Refresh integrity")
        context.insert(household)
        try context.save()
        return (container, context, household, directory)
    }

    private func savedDish(in context: ModelContext, household: Household) throws -> Dish {
        var saved = ImportedRecipe(name: "Die echte Sauce Bolognese von tillek", sourceURL: bologneseURL)
        saved.ingredientLines = ["500 g Rinderhackfleisch", "1 Zwiebel"]
        saved.instructions = "Meine Notizen."
        saved.servings = 4
        saved.needsReview = false
        let dish = DishBuilder.makeDish(from: saved, household: household, createdByName: "Me", context: context)
        dish.rating = 4
        try context.save()
        return dish
    }

    @Test func refreshRejectsAnUnnamedIngredientListWithoutTouchingSavedRows() throws {
        let (container, context, household, directory) = try makeStore()
        _ = container
        defer { try? FileManager.default.removeItem(at: directory) }
        let dish = try savedDish(in: context, household: household)
        let lineIDs = dish.sortedIngredients.map(\.uuid)
        let catalogueCount = try context.fetchCount(FetchDescriptor<Ingredient>())
        let lineCount = try context.fetchCount(FetchDescriptor<DishIngredient>())

        var fetched = ImportedRecipe(name: "Neuer Titel", sourceURL: bologneseURL)
        fetched.ingredientLines = unitOnlyLines
        fetched.instructions = "Neue Zubereitung."
        fetched.servings = 6

        #expect(throws: DishBuilder.RefreshError.invalidIngredients(missingNameCount: unitOnlyLines.count)) {
            try DishBuilder.refresh(fetched, to: dish, context: context, selection: .all)
        }
        // A forged selection with a partially named list is refused as well.
        fetched.ingredientLines = ["125 g Butter", "2 EL"]
        #expect(throws: DishBuilder.RefreshError.self) {
            try DishBuilder.refresh(fetched, to: dish, context: context, selection: .init(ingredients: true))
        }

        #expect(dish.sortedIngredients.map(\.uuid) == lineIDs)
        #expect(try context.fetchCount(FetchDescriptor<Ingredient>()) == catalogueCount)
        #expect(try context.fetchCount(FetchDescriptor<DishIngredient>()) == lineCount)
        #expect(dish.name == "Die echte Sauce Bolognese von tillek")
        #expect(dish.recipeText == "Meine Notizen.")
        #expect(dish.servings == 4)
        let names = try context.fetch(FetchDescriptor<Ingredient>()).map(\.name)
        #expect(!names.contains("125 g"))

        // Other fields can still be applied without the ingredients.
        try DishBuilder.refresh(fetched, to: dish, context: context, selection: .init(title: true, instructions: true))
        #expect(dish.name == "Neuer Titel")
        #expect(dish.recipeText == "Neue Zubereitung.")
        #expect(dish.sortedIngredients.map(\.uuid) == lineIDs)
    }

    @Test func validRefreshRepairsTheDishIdempotently() async throws {
        let (container, context, household, directory) = try makeStore()
        _ = container
        defer { try? FileManager.default.removeItem(at: directory) }
        let dish = try savedDish(in: context, household: household)
        let result = try await offlineParser.importExtraction(
            fromHTML: try fixture("bolognese-three-column.html"), sourceURL: bologneseURL
        )
        let selection = DishBuilder.RefreshSelection(ingredients: true, servings: true)

        try DishBuilder.refresh(result.recipe, to: dish, context: context, selection: selection)
        let firstNames = dish.sortedIngredients.compactMap { $0.ingredient?.name }
        let catalogueCount = try context.fetchCount(FetchDescriptor<Ingredient>())

        #expect(dish.sortedIngredients.count == 13)
        #expect(dish.sortedIngredients.map(\.rawText) == bologneseLines)
        #expect(firstNames.contains("Butter"))
        #expect(firstNames.contains("Meersalz und Pfeffer"))
        #expect(!firstNames.contains { GermanUnitParser.validity(of: $0) != .valid })
        #expect(dish.servings == 6)
        #expect(dish.rating == 4)

        try DishBuilder.refresh(result.recipe, to: dish, context: context, selection: selection)
        #expect(dish.sortedIngredients.count == 13)
        #expect(dish.sortedIngredients.compactMap { $0.ingredient?.name } == firstNames)
        #expect(try context.fetchCount(FetchDescriptor<Ingredient>()) == catalogueCount)
        #expect(try context.fetchCount(FetchDescriptor<DishIngredient>()) == 13)
    }

    @Test func importNeverCreatesCatalogueIngredientsForUnnamedLines() throws {
        let (container, context, household, directory) = try makeStore()
        _ = container
        defer { try? FileManager.default.removeItem(at: directory) }
        var recipe = ImportedRecipe(name: "Bolognese", sourceURL: bologneseURL)
        recipe.ingredientLines = ["125 g Butter", "2 EL", "Salz", "3 Stück(e)"]
        recipe.instructions = "Garen."
        recipe.needsReview = false

        let result = RecipeImportCommitter.importAll([recipe], household: household, createdByName: "Me", context: context)
        let dish = try #require(result.dishesForPlanning.first)
        let names = try context.fetch(FetchDescriptor<Ingredient>()).map(\.name)

        #expect(dish.sortedIngredients.map(\.rawText) == ["125 g Butter", "Salz"])
        #expect(names.contains("Butter") && names.contains("Salz"))
        #expect(names.allSatisfy(GermanUnitParser.hasIngredientName))
        #expect(dish.needsReview)
    }
}

private struct FixedRecipeAIExtractor: RecipeAIExtractor {
    let availability: RecipeAIAvailability
    let result: RecipeAIExtraction?

    func extract(from representation: RecipeWebPageRepresentation) async -> RecipeAIExtraction? {
        result
    }
}
