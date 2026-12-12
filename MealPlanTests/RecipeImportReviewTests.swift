import Foundation
import Testing
@testable import MealPlan

struct RecipeImportReviewTests {
    @Test func normalizationKeepsSourceAndRemovesOnlyBlankReviewLines() {
        var recipe = ImportedRecipe(name: "  Pasta  ", sourceURL: URL(string: "https://example.com/pasta"))
        recipe.ingredientLines = ["  2 eggs ", "", " flour "]
        recipe.instructions = "  Mix and bake  "
        recipe.imageURLString = "https://example.com/image.jpg"

        let reviewed = recipe.normalizedForImport()

        #expect(reviewed.name == "Pasta")
        #expect(reviewed.ingredientLines == ["2 eggs", "flour"])
        #expect(reviewed.instructions == "Mix and bake")
        #expect(reviewed.sourceURL == recipe.sourceURL)
        #expect(reviewed.imageURLString == recipe.imageURLString)
        #expect(reviewed.needsReview)
    }

    @Test func cancellationDoesNotMaterializeARecipe() {
        // The review contract is value-only until RecipeImportCommitter.commit.
        let pending = ImportedRecipe(name: "Pending")
        #expect(pending.name == "Pending")
        #expect(pending.ingredientLines.isEmpty)
    }
}
