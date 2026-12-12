import Foundation
import Testing
@testable import MealPlan

struct ManualRecipeDraftTests {
    @Test func batchLinesKeepOrderAndDoNotSplitCommas() {
        let lines = ManualRecipeDraft.ingredientLines(from: "- 200 g flour\r\n2 eggs, separated\n\n3. oil")
        #expect(lines == ["200 g flour", "2 eggs, separated", "oil"])
    }

    @Test func pendingIngredientIsIncludedInValidationAndRecipe() {
        var draft = ManualRecipeDraft(name: "Pasta", ingredients: [
            ManualRecipeIngredientDraft(text: "200 g Mehl"),
            ManualRecipeIngredientDraft(text: "Salz nach Geschmack")
        ])
        #expect(draft.validation().canSave)
        #expect(draft.importedRecipe().ingredientLines == ["200 g Mehl", "Salz nach Geschmack"])
        draft.ingredients[1].text = "200 g"
        #expect(!draft.validation().canSave)
    }

    @Test func cancellationIsValueOnly() {
        var draft = ManualRecipeDraft(name: "Soup")
        draft.appendIngredientText("1 carrot\n2 tbsp oil")
        let copy = draft
        draft.name = "Changed"
        #expect(copy.name == "Soup")
        #expect(copy.ingredients.map(\.text) == ["1 carrot", "2 tbsp oil"])
    }
}
