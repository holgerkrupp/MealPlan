import Foundation
import Testing
@testable import MealPlan

struct IngredientEntryDraftTests {
    @Test func splitLinesPreservesDecimalCommasAndNotes() {
        #expect(IngredientEntryDrafts.splitLines("• 1,5 EL Öl (mild)\r\n2 Eier\n\n3. Salz nach Geschmack") == ["1,5 EL Öl (mild)", "2 Eier", "Salz nach Geschmack"])
    }

    @Test func invalidPendingTextIsRetainedForCorrection() {
        let pending = IngredientEntryDrafts.flushPending("125 g")
        #expect(pending?.isValid == false)
        #expect(pending?.rawText == "125 g")
        #expect(IngredientEntryDrafts.flushPending("   ") == nil)
    }

    @Test func batchDraftsKeepOrderAndFlagHeaders() {
        let drafts = IngredientEntryDrafts.drafts(from: "200 g Mehl\nZutaten\nSalz nach Geschmack")
        #expect(drafts.map(\.rawText) == ["200 g Mehl", "Zutaten", "Salz nach Geschmack"])
        #expect(drafts.map(\.isValid) == [true, false, true])
    }

    @Test func reorderDestinationAndStableIDsArePreserved() {
        let a = DishIngredient(rawText: "A", sortIndex: 4)
        let b = DishIngredient(rawText: "B", sortIndex: 9)
        let c = DishIngredient(rawText: "C", sortIndex: 20)
        let reordered = IngredientEntryDrafts.reordered([a, b, c], movingOffsets: [0], to: 3)
        #expect(reordered.map(\.rawText) == ["B", "C", "A"])
        #expect(reordered.map(\.sortIndex) == [0, 1, 2])
        #expect(reordered[2].uuid == a.uuid)
    }
}
