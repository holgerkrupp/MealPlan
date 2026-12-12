import SwiftUI

/// The editable, pre-persistence portion of a single recipe import.
///
/// This view deliberately edits an `ImportedRecipe` value. It must not receive
/// a Dish: until the user confirms, no SwiftData object exists to orphan or
/// accidentally save.
@MainActor
struct RecipeImportReviewFields: View {
    @Binding var recipe: ImportedRecipe
    var warnings: [String] = []

    var body: some View {
        if !warnings.isEmpty {
            Section {
                ForEach(warnings, id: \.self) { warning in
                    Label(warning, systemImage: "exclamationmark.triangle")
                }
            } header: {
                Text(String(localized: "Needs review"))
            }
        }

        Section {
            TextField(String(localized: "Recipe name"), text: $recipe.name)
            if let source = recipe.sourceURL?.host() {
                LabeledContent(String(localized: "Source"), value: source)
            }
        } header: {
            Text(String(localized: "Recipe"))
        }

        Section(String(localized: "Details")) {
            TextField(String(localized: "Servings"), text: servings)
        }

        Section(String(localized: "Ingredients")) {
            ForEach(recipe.ingredientLines.indices, id: \.self) { index in
                TextField(String(localized: "Ingredient"), text: Binding(
                    get: { recipe.ingredientLines[index] },
                    set: { recipe.ingredientLines[index] = $0 }
                ))
            }
            .onDelete { recipe.ingredientLines.remove(atOffsets: $0) }
            Button(String(localized: "Add ingredient"), systemImage: "plus") {
                recipe.ingredientLines.append("")
            }
        }

        Section(String(localized: "Instructions")) {
            TextEditor(text: Binding(
                get: { recipe.instructions ?? "" },
                set: { recipe.instructions = $0 }
            ))
            .frame(minHeight: 150)
        }
    }

    private var servings: Binding<String> {
        Binding(
            get: { recipe.servings.map(String.init) ?? "" },
            set: { recipe.servings = Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
        )
    }
}

extension ImportedRecipe {
    /// Normalizes only user-edited review fields; source metadata and extracted
    /// image/provenance remain untouched.
    func normalizedForImport() -> ImportedRecipe {
        var value = self
        value.name = value.name.trimmingCharacters(in: .whitespacesAndNewlines)
        value.ingredientLines = value.ingredientLines.map {
            $0.trimmingCharacters(in: .whitespacesAndNewlines)
        }.filter { !$0.isEmpty }
        value.instructions = value.instructions?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        value.needsReview = true
        return value
    }
}
