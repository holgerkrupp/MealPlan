import SwiftUI
import SwiftData
import PhotosUI
import UniformTypeIdentifiers

/// Scans a printed recipe into a brand-new dish.
///
/// The cook points the camera at a recipe book (or picks a screenshot or a
/// PDF), text recognition runs on this device, and the name, ingredients and
/// method are pulled apart into an editable review. Saving creates the dish and
/// opens it for a final check — imports are guesswork, so it lands flagged for
/// review.
@MainActor
struct ScanRecipeSheet: View {
    /// Handed the freshly created dish so the caller can open its editor.
    var onCreate: (Dish) -> Void

    @Environment(AppState.self) private var appState
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss

    @State private var photoItems: [PhotosPickerItem] = []
    @State private var showingDocumentScanner = false
    @State private var showingPDFPicker = false
    @State private var isScanning = false
    @State private var hasScanned = false
    @State private var recipe = ImportedRecipe(name: "")
    @State private var errorMessage: String?

    private var hasContent: Bool {
        !recipe.name.isEmpty || !recipe.ingredientLines.isEmpty || recipe.instructions != nil
    }

    var body: some View {
        NavigationStack {
            Form {
                sourceSection

                if isScanning {
                    Section { ProgressView(String(localized: "Recognizing recipe…")) }
                }

                if hasContent {
                    RecipeImportReviewFields(recipe: $recipe)
                } else if hasScanned && !isScanning {
                    Section {
                        Text("No readable text was found. Try again with more light or a straighter angle.")
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle(String(localized: "Scan a recipe"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(localized: "Cancel"), role: .cancel) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "Save"), action: save)
                        .disabled(isScanning || !hasContent)
                }
            }
            .onChange(of: photoItems) { _, items in
                Task { await scanPhotos(items) }
            }
            #if os(iOS)
            .fullScreenCover(isPresented: $showingDocumentScanner) {
                DocumentScanner { pages in Task { await scan(pages) } }
                    .ignoresSafeArea()
            }
            #endif
            .fileImporter(isPresented: $showingPDFPicker, allowedContentTypes: [.pdf]) { result in
                guard case .success(let url) = result else { return }
                let accessing = url.startAccessingSecurityScopedResource()
                defer { if accessing { url.stopAccessingSecurityScopedResource() } }
                guard let data = try? Data(contentsOf: url) else {
                    errorMessage = String(localized: "That PDF couldn’t be read.")
                    return
                }
                Task { await scan(RecipeTextScanner.images(fromPDF: data)) }
            }
            .alert(
                String(localized: "Couldn’t scan recipe"),
                isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })
            ) {
                Button(String(localized: "OK"), role: .cancel) {}
            } message: {
                Text(errorMessage ?? "")
            }
        }
    }

    // MARK: - Sections

    @ViewBuilder
    private var sourceSection: some View {
        Section {
            #if os(iOS)
            Button { showingDocumentScanner = true } label: {
                Label(String(localized: "Scan with camera"), systemImage: "camera.viewfinder")
            }
            #endif
            PhotosPicker(selection: $photoItems, maxSelectionCount: 10, matching: .images) {
                Label(String(localized: "Choose photos or screenshots"), systemImage: "photo.on.rectangle")
            }
            Button { showingPDFPicker = true } label: {
                Label(String(localized: "Choose a PDF"), systemImage: "doc.richtext")
            }
        } footer: {
            Text("Point the camera at a recipe book, or pick screenshots. Text recognition runs on this device. Printed recipes work best; handwriting may need more corrections.")
        }
    }

    // MARK: - Work

    private func scanPhotos(_ items: [PhotosPickerItem]) async {
        var data: [Data] = []
        for item in items {
            if let value = try? await item.loadTransferable(type: Data.self) { data.append(value) }
        }
        photoItems.removeAll()
        await scan(data)
    }

    private func scan(_ images: [Data]) async {
        guard !images.isEmpty else { return }
        isScanning = true
        defer { isScanning = false; hasScanned = true }
        do {
            var pages: [String] = []
            for image in images {
                let text = try await RecipeTextScanner.recognize(imageData: image)
                if !text.isEmpty { pages.append(text) }
            }
            guard !pages.isEmpty else { return }
            let draft = await RecipeExtractor.extract(from: pages.joined(separator: "\n\n"))
            if recipe.name.isEmpty { recipe.name = draft.name }
            recipe.ingredientLines += draft.ingredientLines
            recipe.instructions = [recipe.instructions, draft.instructions]
                .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n\n").nilIfEmpty
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func save() {
        let plan = RecipeImportPlanner.plan([recipe.normalizedForImport()], against:
            RecipeImportCommitter.existingDishes(in: appState.currentHousehold, context: context))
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
    ScanRecipeSheet { _ in }
        .environment(AppState.preview)
        .modelContainer(PreviewData.container)
}
