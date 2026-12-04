import Foundation
import SwiftData
import Testing
@testable import MealPlan

@MainActor
struct IngredientCleanupTests {
    @Test func findsExistingDuplicateWithEvidenceAndRecipeExamples() throws {
        let (container, storeDirectory) = try makeTestModelContainer()
        defer { try? FileManager.default.removeItem(at: storeDirectory) }
        let context = container.mainContext
        let household = Household(name: "Home")
        let canonical = Ingredient(name: "Joghurt", category: .dairy)
        let duplicate = Ingredient(name: "Jogurt", category: .other)
        let dish = Dish(name: "Breakfast bowl")
        let line = DishIngredient(rawText: "200 g Jogurt")
        line.dish = dish
        line.ingredient = duplicate
        dish.ingredients = [line]
        household.ingredients = [canonical, duplicate]
        household.dishes = [dish]
        canonical.household = household
        duplicate.household = household
        dish.household = household
        context.insert(household)
        context.insert(canonical)
        context.insert(duplicate)
        context.insert(dish)
        context.insert(line)
        try context.save()

        let suggestion = try #require(IngredientCleanupService.suggestions(in: household).first)
        #expect(suggestion.canonical === canonical)
        #expect(suggestion.duplicate === duplicate)
        #expect(suggestion.duplicateDishes.map(\.name) == ["Breakfast bowl"])
        #expect(suggestion.categoryDiffers)
        #expect(suggestion.reasons.contains(.spellingDistance))
    }

    @Test func keepSeparatePersistsAndRemovesPairFromReview() throws {
        let (container, storeDirectory) = try makeTestModelContainer()
        defer { try? FileManager.default.removeItem(at: storeDirectory) }
        let context = container.mainContext
        let household = Household(name: "Home")
        let canonical = Ingredient(name: "Joghurt")
        let duplicate = Ingredient(name: "Jogurt")
        canonical.household = household
        duplicate.household = household
        household.ingredients = [canonical, duplicate]
        context.insert(household)
        context.insert(canonical)
        context.insert(duplicate)
        try context.save()

        let suggestion = try #require(IngredientCleanupService.suggestions(in: household).first)
        IngredientCleanupService.keepSeparate(suggestion)
        try context.save()

        #expect(IngredientCleanupService.suggestions(in: household).isEmpty)
        #expect(canonical.rejectsMatch(for: duplicate.name))
    }

    @Test func mergeCanRenameCanonicalAndKeepsRelationshipsUndoable() throws {
        let (container, storeDirectory) = try makeTestModelContainer()
        defer { try? FileManager.default.removeItem(at: storeDirectory) }
        let context = container.mainContext
        let household = Household(name: "Home")
        let canonical = Ingredient(name: "Joghurt")
        let duplicate = Ingredient(name: "Jogurt")
        let dish = Dish(name: "Breakfast")
        let line = DishIngredient(rawText: "Jogurt")
        line.dish = dish
        line.ingredient = duplicate
        dish.ingredients = [line]
        household.ingredients = [canonical, duplicate]
        household.dishes = [dish]
        canonical.household = household
        duplicate.household = household
        dish.household = household
        context.insert(household)
        context.insert(canonical)
        context.insert(duplicate)
        context.insert(dish)
        context.insert(line)
        try context.save()

        let suggestion = try #require(IngredientCleanupService.suggestions(in: household).first)
        try IngredientCleanupService.merge(suggestion, canonicalName: "Naturjoghurt", context: context)

        #expect(canonical.name == "Naturjoghurt")
        #expect(line.ingredient === canonical)
        #expect((canonical.aliases ?? []).contains { $0.normalizedName == "joghurt" })
        #expect(try context.fetch(FetchDescriptor<Ingredient>()).count == 1)
    }

    @Test func bilingualDuplicateGroupUsesOneCanonicalAndBatchLeavesOneRow() throws {
        let (container, storeDirectory) = try makeTestModelContainer()
        defer { try? FileManager.default.removeItem(at: storeDirectory) }
        let context = container.mainContext
        let household = Household(name: "Home")
        let salt = Ingredient(name: "Salt")
        salt.modifiedAt = Date(timeIntervalSince1970: 1)
        let duplicates = (0..<3).map { index -> Ingredient in
            let ingredient = Ingredient(name: "Salz")
            ingredient.modifiedAt = Date(timeIntervalSince1970: TimeInterval(index + 2))
            return ingredient
        }
        household.ingredients = [salt] + duplicates
        for ingredient in household.ingredients ?? [] {
            ingredient.household = household
            context.insert(ingredient)
        }
        context.insert(household)
        try context.save()

        let suggestions = IngredientCleanupService.suggestions(in: household)
        #expect(suggestions.count == 3)
        #expect(suggestions.allSatisfy { $0.canonical === salt })
        #expect(IngredientCleanupService.highConfidenceNonConflicting(in: household).count == 3)

        for suggestion in IngredientCleanupService.highConfidenceNonConflicting(in: household) {
            try IngredientCleanupService.merge(suggestion, context: context)
        }
        #expect(try context.fetch(FetchDescriptor<Ingredient>()).count == 1)
        #expect((salt.aliases ?? []).contains { $0.normalizedName == "salz" })
    }

    @Test func automaticReconciliationIsBoundedAndIdempotentlyMergesExactAndMarkedNames() throws {
        let (container, storeDirectory) = try makeTestModelContainer()
        defer { try? FileManager.default.removeItem(at: storeDirectory) }
        let context = container.mainContext
        let household = Household(name: "Home")
        let canonical = Ingredient(name: "Butter")
        canonical.uuid = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
        let exactDuplicate = Ingredient(name: "butter")
        exactDuplicate.uuid = UUID(uuidString: "00000000-0000-0000-0000-000000000002")!
        let markedDuplicate = Ingredient(name: "Butter* ")
        markedDuplicate.uuid = UUID(uuidString: "00000000-0000-0000-0000-000000000003")!
        let doubleMarked = Ingredient(name: "Butter**")
        doubleMarked.uuid = UUID(uuidString: "00000000-0000-0000-0000-000000000004")!
        let dish = Dish(name: "Butter toast")
        let line = DishIngredient(rawText: "Butter* on toast")
        line.dish = dish
        line.ingredient = markedDuplicate
        dish.ingredients = [line]
        household.ingredients = [canonical, exactDuplicate, markedDuplicate, doubleMarked]
        household.dishes = [dish]
        for ingredient in household.ingredients ?? [] {
            ingredient.household = household
            context.insert(ingredient)
        }
        dish.household = household
        context.insert(household)
        context.insert(dish)
        context.insert(line)
        try context.save()

        #expect(try IngredientCleanupService.reconcileObviousDuplicates(in: household, context: context, limit: 1) == 1)
        #expect((household.ingredients ?? []).contains(where: { $0 === canonical }))
        #expect((household.ingredients ?? []).contains(where: { $0 === markedDuplicate }))

        #expect(try IngredientCleanupService.reconcileObviousDuplicates(in: household, context: context, limit: 1) == 1)
        #expect(line.ingredient === canonical)
        #expect((canonical.aliases ?? []).contains { $0.normalizedName == Ingredient.normalize(markedDuplicate.name) })
        #expect((household.ingredients ?? []).contains(where: { $0 === doubleMarked }))
        #expect(try IngredientCleanupService.reconcileObviousDuplicates(in: household, context: context) == 0)
    }

    @Test func automaticReconciliationLeavesConflictsForReviewButUsesSoleStockOwner() throws {
        let (container, storeDirectory) = try makeTestModelContainer()
        defer { try? FileManager.default.removeItem(at: storeDirectory) }
        let context = container.mainContext
        let household = Household(name: "Home")

        let stockCanonical = Ingredient(name: "Milk")
        let stockDuplicate = Ingredient(name: "Milk")
        stockCanonical.inventoryMode = .have
        stockDuplicate.inventoryMode = .have
        stockCanonical.inventoryQuantity = Quantity(value: 1, dimension: .volume)
        stockDuplicate.inventoryQuantity = Quantity(value: 2, dimension: .volume)

        let metadataCanonical = Ingredient(name: "Oil", category: .other)
        let metadataDuplicate = Ingredient(name: "Oil", category: .dairy)

        let singleStockCanonical = Ingredient(name: "Sugar")
        let singleStockDuplicate = Ingredient(name: "Sugar")
        singleStockCanonical.inventoryMode = .have

        let separateCanonical = Ingredient(name: "Salt")
        let separateDuplicate = Ingredient(name: "Salt")
        IngredientIdentity.rejectMatch(named: separateDuplicate.name, for: separateCanonical, on: separateDuplicate)

        let bilingualOne = Ingredient(name: "Salz")
        let bilingualTwo = Ingredient(name: "Salt")
        household.ingredients = [
            stockCanonical, stockDuplicate, metadataCanonical, metadataDuplicate,
            singleStockCanonical, singleStockDuplicate, separateCanonical, separateDuplicate,
            bilingualOne, bilingualTwo,
        ]
        for ingredient in household.ingredients ?? [] {
            ingredient.household = household
            context.insert(ingredient)
        }
        context.insert(household)
        try context.save()

        #expect(try IngredientCleanupService.reconcileObviousDuplicates(in: household, context: context) == 1)
        #expect((household.ingredients ?? []).count == 9)
        #expect(stockCanonical.inventoryQuantity?.value == 1)
        #expect(stockDuplicate.inventoryQuantity?.value == 2)
        #expect((household.ingredients ?? []).contains(where: { $0 === stockDuplicate }))
    }

    @Test func exactGroupUsesSoleStockOwnerPreservesLinksAndIsIdempotent() throws {
        let (container, storeDirectory) = try makeTestModelContainer()
        defer { try? FileManager.default.removeItem(at: storeDirectory) }
        let context = container.mainContext
        let household = Household(name: "Home")
        let stocked = Ingredient(name: "Butter")
        stocked.uuid = UUID(uuidString: "00000000-0000-0000-0000-000000000101")!
        stocked.inventoryMode = .out
        stocked.inventoryNote = "Buy unsalted"
        let duplicateNames = ["butter", "Butter*", "BUTTER"]
        let duplicates = duplicateNames.enumerated().map { index, name in
            let ingredient = Ingredient(name: name)
            ingredient.uuid = UUID(uuidString: "00000000-0000-0000-0000-00000000010\(index + 2)")!
            ingredient.isPantryStaple = true
            return ingredient
        }
        let dish = Dish(name: "Butter toast")
        let line = DishIngredient(canonicalValue: 125, dimension: .mass, displayUnit: "g", rawText: "Butter* 125 g")
        line.dish = dish
        line.ingredient = duplicates[1]
        dish.ingredients = [line]
        let item = ShoppingListItem(name: "Butter*", isManual: true)
        item.canonicalValue = 125
        item.canonicalDimensionRaw = QuantityDimension.mass.rawValue
        item.displayText = "125 g"
        item.ingredient = duplicates[1]
        item.household = household

        household.ingredients = [duplicates[2], stocked, duplicates[0], duplicates[1]]
        household.dishes = [dish]
        stocked.household = household
        for ingredient in duplicates { ingredient.household = household }
        dish.household = household
        context.insert(household)
        for ingredient in household.ingredients ?? [] { context.insert(ingredient) }
        context.insert(dish)
        context.insert(line)
        context.insert(item)
        try context.save()

        let plans = IngredientCleanupService.groupPlans(in: household)
        let plan = try #require(plans.first)
        #expect(plan.canonicalUUID == stocked.uuid)
        #expect(plan.automaticMergeCount == 3)
        #expect(plan.reviewUUIDs.isEmpty)

        #expect(try IngredientCleanupService.reconcileObviousDuplicates(in: household, context: context) == 3)
        #expect((household.ingredients ?? []).count == 1)
        #expect((household.ingredients ?? []).first?.uuid == stocked.uuid)
        #expect(stocked.inventoryMode == .out)
        #expect(stocked.inventoryNote == "Buy unsalted")
        #expect(stocked.isPantryStaple)
        #expect(line.ingredient === stocked)
        #expect(item.ingredient === stocked)
        #expect(item.canonicalValue == 125)
        #expect(try IngredientCleanupService.reconcileObviousDuplicates(in: household, context: context) == 0)
        #expect(stocked.uuid == UUID(uuidString: "00000000-0000-0000-0000-000000000101")!)
    }

    @Test func multipleStockRowsProduceOneReviewGroupAndDoNotMerge() throws {
        let (container, storeDirectory) = try makeTestModelContainer()
        defer { try? FileManager.default.removeItem(at: storeDirectory) }
        let context = container.mainContext
        let household = Household(name: "Home")
        let first = Ingredient(name: "Flour")
        let second = Ingredient(name: "flour")
        first.inventoryMode = .have
        second.inventoryMode = .low
        first.modifiedAt = Date(timeIntervalSince1970: 1)
        second.modifiedAt = Date(timeIntervalSince1970: 2)
        household.ingredients = [second, first]
        first.household = household
        second.household = household
        context.insert(household)
        context.insert(first)
        context.insert(second)
        try context.save()

        let plan = try #require(IngredientCleanupService.groupPlans(in: household).first)
        #expect(plan.hasStockConflict)
        #expect(plan.reviewUUIDs.count == 1)
        #expect(plan.automaticMergeUUIDs.isEmpty)
        #expect(try IngredientCleanupService.reconcileObviousDuplicates(in: household, context: context) == 0)
        #expect((household.ingredients ?? []).count == 2)
    }

    @Test func confirmedDeleteKeepsRecipeAndShoppingValuesButUnlinksThem() throws {
        let (container, storeDirectory) = try makeTestModelContainer()
        defer { try? FileManager.default.removeItem(at: storeDirectory) }
        let context = container.mainContext
        let household = Household(name: "Home")
        let canonical = Ingredient(name: "Butter")
        let duplicate = Ingredient(name: "Butter*")
        let dish = Dish(name: "Toast")
        let line = DishIngredient(
            canonicalValue: 125,
            dimension: .mass,
            displayUnit: "g",
            rawText: "Butter* 125 g"
        )
        line.dish = dish
        line.ingredient = duplicate
        dish.ingredients = [line]
        let item = ShoppingListItem(name: "Butter*", isManual: true)
        item.canonicalValue = 125
        item.dimension = .mass
        item.displayText = "125 g"
        item.isChecked = true
        item.ingredient = duplicate
        item.household = household
        household.ingredients = [canonical, duplicate]
        household.dishes = [dish]
        canonical.household = household
        duplicate.household = household
        dish.household = household
        context.insert(household)
        context.insert(canonical)
        context.insert(duplicate)
        context.insert(dish)
        context.insert(line)
        context.insert(item)
        try context.save()

        let match = IngredientMatching.result(for: duplicate.name, in: [canonical])
        let suggestion = IngredientCleanupSuggestion(canonical: canonical, duplicate: duplicate, match: match)
        try IngredientCleanupService.deleteDuplicateKeepingUnlinkedUses(suggestion, context: context)

        #expect((household.ingredients ?? []).count == 1)
        #expect((household.ingredients ?? []).first === canonical)
        #expect(line.ingredient == nil)
        #expect(line.rawText == "Butter* 125 g")
        #expect(line.canonicalValue == 125)
        #expect(item.ingredient == nil)
        #expect(item.name == "Butter*")
        #expect(item.canonicalValue == 125)
        #expect(item.displayText == "125 g")
        #expect(item.isChecked)
    }

    // MARK: #182 — rows sharing one uuid (a synced record applied twice)

    /// Builds a household whose catalogue holds two rows with one uuid plus a
    /// genuine exact duplicate, each linked from a recipe line.
    private func makeHouseholdWithSameUUIDRows(context: ModelContext) throws
        -> (household: Household, lines: [DishIngredient])
    {
        let sharedID = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
        let household = Household(name: "Home")
        let first = Ingredient(name: "Butter")
        first.uuid = sharedID
        let twin = Ingredient(name: "Butter")
        twin.uuid = sharedID
        let exactDuplicate = Ingredient(name: "butter")
        exactDuplicate.uuid = UUID(uuidString: "00000000-0000-0000-0000-000000000002")!
        let dish = Dish(name: "Butter toast")
        var lines: [DishIngredient] = []
        for ingredient in [first, twin, exactDuplicate] {
            let line = DishIngredient(rawText: "10 g \(ingredient.name)")
            line.dish = dish
            line.ingredient = ingredient
            lines.append(line)
        }
        dish.ingredients = lines
        household.ingredients = [first, twin, exactDuplicate]
        household.dishes = [dish]
        for ingredient in household.ingredients ?? [] {
            ingredient.household = household
            context.insert(ingredient)
        }
        dish.household = household
        context.insert(household)
        context.insert(dish)
        lines.forEach { context.insert($0) }
        try context.save()
        return (household, lines)
    }

    private func expectRecipeLinksIntact(_ lines: [DishIngredient], in household: Household) {
        let catalogue = household.ingredients ?? []
        for line in lines {
            let linked = line.ingredient
            #expect(linked != nil)
            #expect(catalogue.contains(where: { $0 === linked }))
            #expect(line.rawText?.hasPrefix("10 g ") == true)
        }
    }

    @Test func automaticReconciliationToleratesRowsSharingOneUUID() throws {
        let (container, storeDirectory) = try makeTestModelContainer()
        defer { try? FileManager.default.removeItem(at: storeDirectory) }
        let context = container.mainContext
        let (household, lines) = try makeHouseholdWithSameUUIDRows(context: context)

        // Build 94 trapped here in Dictionary(uniqueKeysWithValues:).
        let merged = try IngredientCleanupService.reconcileObviousDuplicates(in: household, context: context)
        #expect(merged >= 1)
        #expect((household.ingredients ?? []).count == 3 - merged)
        expectRecipeLinksIntact(lines, in: household)

        // Repeated passes (the app reruns this after every save) stay safe.
        for _ in 0..<3 {
            _ = try IngredientCleanupService.reconcileObviousDuplicates(in: household, context: context)
        }
        #expect(!(household.ingredients ?? []).isEmpty)
        expectRecipeLinksIntact(lines, in: household)
        #expect(lines.allSatisfy { $0.dish != nil })
    }

    @Test func reviewedMergeToleratesRowsSharingOneUUID() throws {
        let (container, storeDirectory) = try makeTestModelContainer()
        defer { try? FileManager.default.removeItem(at: storeDirectory) }
        let context = container.mainContext
        let (household, lines) = try makeHouseholdWithSameUUIDRows(context: context)

        let plans = IngredientCleanupService.groupPlans(in: household)
        _ = try IngredientCleanupService.merge(plans, in: household, context: context)
        _ = try IngredientCleanupService.merge(plans, in: household, context: context)

        #expect(!(household.ingredients ?? []).isEmpty)
        expectRecipeLinksIntact(lines, in: household)
    }
}
