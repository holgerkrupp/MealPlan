import SwiftUI
import SwiftData

/// Turns recipe text the cook copied elsewhere — a website, a message, a
/// note — into a brand-new dish.
///
/// The clipboard is only ever read through an explicit action: the system
/// Paste button, or the cook pasting into the text box themselves. The text
/// then goes through the same extraction as a scanned page (the on-device
/// model where available, the layout heuristic otherwise) into the same
/// editable review. If nothing can be told apart, the original text is kept
/// as the method, so a save never loses what was pasted.
@MainActor
struct PasteRecipeSheet: View {
    /// Handed the freshly created dish so the caller can open its editor.
    var onCreate: (Dish) -> Void

    @Environment(AppState.self) private var appState
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss

    @State private var pastedText = ""
    @State private var isRecognizing = false
    @State private var hasRecognized = false
    @State private var recipe = ImportedRecipe(name: "")
    @State private var errorMessage: String?

    private var hasText: Bool {
        !pastedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        NavigationStack {
            Form {
                textSection

                if isRecognizing {
                    Section { ProgressView(String(localized: "Recognizing recipe…")) }
                }

                if hasRecognized {
                    RecipeImportReviewFields(recipe: $recipe)
                }
            }
            .formStyle(.grouped)
            .navigationTitle(String(localized: "Paste a recipe"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(localized: "Cancel"), role: .cancel) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "Save"), action: save)
                        .disabled(isRecognizing || !hasRecognized || !hasText)
                }
            }
            .alert(String(localized: "Couldn’t save recipe"), isPresented: Binding(
                get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } }
            )) { Button(String(localized: "OK"), role: .cancel) {} } message: {
                Text(errorMessage ?? String(localized: "Please try again."))
            }
        }
    }

    // MARK: - Sections

    private var textSection: some View {
        Section {
            TextEditor(text: $pastedText)
                .frame(minHeight: 160)
                .accessibilityLabel(String(localized: "Recipe text"))
            HStack {
                PasteButton(payloadType: String.self) { strings in
                    let text = strings.joined(separator: "\n")
                    Task { @MainActor in
                        pastedText = text
                        await recognize()
                    }
                }
                .labelStyle(.titleAndIcon)
                Spacer()
                Button(String(localized: "Recognize recipe"), systemImage: "text.viewfinder") {
                    Task { await recognize() }
                }
                .disabled(isRecognizing || !hasText)
            }
        } header: {
            Text(String(localized: "Recipe text"))
        } footer: {
            Text("Paste a recipe copied from a website, a message or a note. It is split into name, ingredients and method on this device. Anything that can't be sorted is kept as the method.")
        }
    }

    // MARK: - Work

    private func recognize() async {
        let text = pastedText
        guard hasText, !isRecognizing else { return }
        isRecognizing = true
        defer { isRecognizing = false }
        let draft = await RecipeExtractor.extract(from: text, source: .pastedText).preservingOriginal(text)
        var imported = ImportedRecipe(name: draft.name)
        imported.ingredientLines = draft.ingredientLines
        imported.instructions = draft.instructions
        recipe = imported
        hasRecognized = true
    }

    private func save() {
        var reviewed = recipe.normalizedForImport()
        if reviewed.name.isEmpty { reviewed.name = String(localized: "New dish") }
        let plan = RecipeImportPlanner.plan(
            [reviewed],
            against: RecipeImportCommitter.existingDishes(in: appState.currentHousehold, context: context)
        )
        let result = RecipeImportCommitter.commit(plan, household: appState.currentHousehold,
            createdByName: appState.currentMemberName, context: context)
        guard !result.persistenceFailed, let dish = result.dishes.first else {
            errorMessage = result.summary
            return
        }
        SharedStore.reloadWidgets()
        dismiss()
        onCreate(dish)
    }
}

#Preview {
    PasteRecipeSheet { _ in }
        .environment(AppState.preview)
        .modelContainer(PreviewData.container)
}
