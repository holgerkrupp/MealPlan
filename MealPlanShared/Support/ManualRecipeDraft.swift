import Foundation
import SwiftData

/// Value-only state for the manual recipe form. Keeping this independent of
/// SwiftData means typing, reordering and cancellation cannot publish a
/// partially edited dish or ingredient catalogue entry.
struct ManualRecipeIngredientDraft: Identifiable, Equatable, Sendable {
    let id: UUID
    var text: String

    init(id: UUID = UUID(), text: String = "") {
        self.id = id
        self.text = text
    }
}

struct ManualRecipeDraft: Equatable, Sendable {
    var name: String
    var servings: Int?
    var yieldUnitRaw: String?
    var yieldLabel: String?
    var prepTimeMinutes: Int?
    var cookTimeMinutes: Int?
    var instructions: String
    var ingredients: [ManualRecipeIngredientDraft]

    init(
        name: String = "",
        servings: Int? = nil,
        yieldUnitRaw: String? = nil,
        yieldLabel: String? = nil,
        prepTimeMinutes: Int? = nil,
        cookTimeMinutes: Int? = nil,
        instructions: String = "",
        ingredients: [ManualRecipeIngredientDraft] = []
    ) {
        self.name = name
        self.servings = servings
        self.yieldUnitRaw = yieldUnitRaw
        self.yieldLabel = yieldLabel
        self.prepTimeMinutes = prepTimeMinutes
        self.cookTimeMinutes = cookTimeMinutes
        self.instructions = instructions
        self.ingredients = ingredients
    }

    /// Lines accepted by the batch editor. Bullets and ordered-list prefixes
    /// are presentation, not ingredient text; commas remain untouched.
    static func ingredientLines(from text: String) -> [String] {
        text.components(separatedBy: .newlines).compactMap { raw in
            var line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            line = line.replacing(/^\s*(?:[-*•]|\d+[.)])\s+/, with: "")
            return line.isEmpty ? nil : line
        }
    }

    mutating func appendIngredientText(_ text: String) {
        for line in Self.ingredientLines(from: text) {
            ingredients.append(ManualRecipeIngredientDraft(text: line))
        }
    }

    mutating func appendPendingIngredient() {
        guard let pending = ingredients.last?.text,
              !pending.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        ingredients.append(ManualRecipeIngredientDraft())
    }

    /// The empty trailing row is UI affordance and must never be persisted.
    var enteredIngredientLines: [String] {
        ingredients.map(\.text).filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    func validation() -> ManualRecipeDraftValidation {
        let lines = enteredIngredientLines
        let ingredientValidation = GermanUnitParser.validate(lines)
        let nameIsEmpty = name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let pending = ingredients.last?.text.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return ManualRecipeDraftValidation(
            nameIsEmpty: nameIsEmpty,
            ingredientValidation: ingredientValidation,
            pendingIngredient: pending.isEmpty ? nil : pending
        )
    }

    func importedRecipe() -> ImportedRecipe {
        var recipe = ImportedRecipe(name: name.trimmingCharacters(in: .whitespacesAndNewlines))
        recipe.ingredientLines = enteredIngredientLines
        recipe.instructions = instructions.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        recipe.servings = servings
        recipe.yieldUnitRaw = yieldUnitRaw?.nilIfEmpty
        recipe.yieldLabel = yieldLabel?.nilIfEmpty
        recipe.prepTimeMinutes = prepTimeMinutes
        recipe.cookTimeMinutes = cookTimeMinutes
        recipe.needsReview = false
        return recipe
    }
}

struct ManualRecipeDraftValidation: Equatable, Sendable {
    let nameIsEmpty: Bool
    let ingredientValidation: IngredientListValidation
    let pendingIngredient: String?

    var canSave: Bool {
        !nameIsEmpty && ingredientValidation.status != .incomplete && ingredientValidation.status != .invalid
    }
}

/// The only persistence entry point needed by the manual editor. It performs
/// all parsing and identity resolution before the model context is saved.
@MainActor
enum ManualRecipeDraftCommitter {
    enum Error: Swift.Error, Equatable {
        case invalidDraft(ManualRecipeDraftValidation)
        case unauthorized
        case persistenceFailed
    }

    @discardableResult
    static func commit(
        _ draft: ManualRecipeDraft,
        household: Household?,
        createdByName: String?,
        context: ModelContext
    ) throws -> Dish {
        let validation = draft.validation()
        guard validation.canSave else { throw Error.invalidDraft(validation) }
        guard HouseholdMutationAuthorization.canMutate(household: household) else {
            throw Error.unauthorized
        }

        var dish: Dish?
        do {
            try context.transaction {
                dish = DishBuilder.makeDish(
                    from: draft.importedRecipe(), household: household,
                    createdByName: createdByName, context: context, savesChanges: false
                )
                try context.save()
            }
            guard let dish else { throw Error.persistenceFailed }
            return dish
        } catch {
            // ModelContext.transaction restores its pre-transaction state.
            // No caller-owned context.rollback() is used, so unrelated edits
            // in the editor or another window are not discarded.
            throw error is Error ? error : Error.persistenceFailed
        }
    }
}
