import SwiftUI
import SwiftData
import PhotosUI
import ImagePlayground

@MainActor
struct DishEditorView: View {
    @Bindable var dish: Dish
    let isNew: Bool

    @Environment(AppState.self) private var appState
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Query private var allDishes: [Dish]

    @Environment(\.supportsImagePlayground) private var supportsImagePlayground

    @State private var photoItems: [PhotosPickerItem] = []
    @State private var showingCamera = false
    @State private var showingImagePlayground = false
    @State private var showingRecipeScanner = false
    @State private var isReloadingLinkedPhoto = false
    @State private var linkedPhotoError: String?
    @State private var newIngredientText = ""
    @State private var showingIngredientPaste = false
    @State private var ingredientPasteText = ""
    @State private var ingredientError: String?
    @State private var sourceURLText = ""
    @State private var appLinkURLText = ""
    @State private var duplicateDish: Dish?
    @State private var saveError: String?
    /// What the recipe read like when the editor opened. A saved translation
    /// describes those words, so changing them drops it — a stale translation
    /// in the kitchen is worse than none.
    @State private var translationBaseline = ""

    init(dish: Dish, isNew: Bool) {
        self._dish = Bindable(wrappedValue: dish)
        self.isNew = isNew
        let householdID = dish.household?.uuid ?? UUID()
        self._allDishes = Query(FetchDescriptor<Dish>(
            predicate: #Predicate { $0.household?.uuid == householdID },
            sortBy: [SortDescriptor(\Dish.name)]
        ))
    }

    var body: some View {
        Form {
            cookingFirstSection
            yieldAndTimingSection
            ingredientsSection
            recipeSection
            optionalDetailsSection
        }
        .formStyle(.grouped)
        .navigationTitle(isNew ? String(localized: "New dish") : String(localized: "Edit dish"))
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button(String(localized: "Cancel"), role: .cancel) { cancel() }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button(String(localized: "Save")) { save() }
                    .disabled(dish.name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .onAppear {
            sourceURLText = dish.sourceURLString ?? ""
            appLinkURLText = dish.deepLinkURLString ?? ""
            translationBaseline = dish.translationSourceSignature
        }
        // Cancel is not the only way out: a sheet can be swiped away, a Mac
        // window closed with its red button, and neither runs `cancel()`. A
        // new dish exists in the store from the moment the editor opens, so
        // whichever way the editor is left, an untouched draft has to go with
        // it — otherwise it stays in the library as an untitled nothing.
        .onDisappear { discardEmptyDraft() }
        .onChange(of: photoItems) { _, items in Task { await loadPhotos(items) } }
        // While the placeholder is still the app's suggestion it follows what
        // the dish becomes; `refreshAutoGlyph` is a no-op once the user picks.
        .onChange(of: dish.name) { _, _ in dish.refreshAutoGlyph() }
        .onChange(of: dish.mealTypeTagsRaw) { _, _ in dish.refreshAutoGlyph() }
        #if os(iOS)
        .sheet(isPresented: $showingCamera) {
            CameraPicker { data in addImage(ImagePreparation.prepared(from: data)) }
                .ignoresSafeArea()
        }
        #endif
        .imagePlaygroundSheet(isPresented: $showingImagePlayground, concepts: imageConcepts) { url in
            guard let data = try? Data(contentsOf: url) else { return }
            addImage(ImagePreparation.prepared(from: data))
        }
        .sheet(isPresented: $showingRecipeScanner) {
            NavigationStack { RecipeScannerView(dish: dish) }
                .dismissesOnOutsideClick()
        }
        .alert(item: $duplicateDish) { duplicate in
            Alert(
                title: Text("Possible duplicate"),
                message: Text(verbatim: "“\(duplicate.name)” is already in your library."),
                primaryButton: .default(Text("Save anyway")) { save(checkDuplicates: false) },
                secondaryButton: .cancel(Text("Keep editing"))
            )
        }
        .alert(
            String(localized: "Could not save recipe"),
            isPresented: Binding(get: { saveError != nil }, set: { if !$0 { saveError = nil } })
        ) {
            Button(String(localized: "OK"), role: .cancel) {}
        } message: {
            Text(saveError ?? String(localized: "The recipe is still open. Check your connection or try saving again."))
        }
    }

    private var cookingFirstSection: some View {
        Section {
            TextField(String(localized: "Recipe name"), text: $dish.name)
                .font(.title3.weight(.semibold))
                .textInputAutocapitalization(.words)
                .submitLabel(.next)
        } header: {
            Text(String(localized: "Recipe"))
        } footer: {
            Text(String(localized: "A name is enough to save a quick dish. Add ingredients and steps when you are ready."))
        }
    }

    private var yieldAndTimingSection: some View {
        Section(String(localized: "Yield and timing")) {
            HStack {
                TextField(String(localized: "Yield"), text: servingsText)
                    #if os(iOS)
                    .keyboardType(.numberPad)
                    #endif
                    .multilineTextAlignment(.trailing)
                    .frame(minWidth: 54, maxWidth: 90)
                Picker(String(localized: "Yield type"), selection: yieldType) {
                    Text(String(localized: "servings")).tag("servings")
                    Text(String(localized: "pieces")).tag("pieces")
                }
                .labelsHidden()
                if dish.yieldIsPieces {
                    TextField(String(localized: "Label"), text: yieldLabel)
                        .frame(maxWidth: 130)
                }
            }
            HStack {
                NaturalDurationField(title: String(localized: "Prep time"), minutes: $dish.prepTimeMinutes)
                NaturalDurationField(title: String(localized: "Cook time"), minutes: $dish.cookTimeMinutes)
            }
        }
    }

    private var servingsText: Binding<String> {
        Binding(get: { String(max(1, dish.servings)) }, set: { value in
            if let parsed = Int(value.filter(\.isNumber)), parsed > 0 { dish.servings = parsed }
        })
    }

    private var yieldType: Binding<String> {
        Binding(get: { dish.yieldIsPieces ? "pieces" : "servings" }, set: {
            dish.yieldUnitRaw = $0 == "pieces" ? "pieces" : nil
            if $0 != "pieces" { dish.yieldLabel = nil }
        })
    }

    private var yieldLabel: Binding<String> {
        Binding(get: { dish.yieldLabel ?? "" }, set: {
            let value = $0.trimmingCharacters(in: .whitespacesAndNewlines)
            dish.yieldLabel = value.isEmpty ? nil : value
        })
    }

    private var optionalDetailsSection: some View {
        DisclosureGroup(String(localized: "More recipe details")) {
            if isNew { scanRecipeButton }
            identitySections
            detailsSection
            organizationSection
            tagsSections
            sourceSection
        }
    }

    // MARK: - Photos

    private var identitySections: some View {
        Group {
            Section(String(localized: "Photos")) {
                photoRow
                if linkedRecipeURL != nil {
                    Button { Task { await reloadPhotoFromLinkedRecipe() } } label: {
                        HStack {
                            Label(String(localized: "Reload photo from recipe link"), systemImage: "arrow.clockwise")
                            if isReloadingLinkedPhoto {
                                Spacer()
                                ProgressView()
                                    .controlSize(.small)
                            }
                        }
                    }
                    .disabled(isReloadingLinkedPhoto)
                }
                if let linkedPhotoError {
                    Text(linkedPhotoError)
                        .font(.footnote)
                        .foregroundStyle(.red)
                }
            }
            Section {
                DishGlyphPicker(dish: dish, tint: DishGlyph.tint(forName: dish.name))
            } footer: {
                Text("Pick an emoji or a symbol to stand in for dishes you don\u{2019}t have a photo of.")
            }
        }
    }

    private var detailsSection: some View {
        Section(String(localized: "Details")) {
            Picker(String(localized: "Season"), selection: Binding(
                get: { dish.season },
                set: { dish.season = $0 }
            )) {
                Text(String(localized: "Any")).tag(Season?.none)
                ForEach(Season.allCases) { season in
                    Text(season.localizedName).tag(Season?.some(season))
                }
            }
        }
    }

    private var organizationSection: some View {
        Section(String(localized: "Organization")) {
            Toggle(String(localized: "Favorite"), isOn: $dish.isFavorite)
            Picker(String(localized: "Rating"), selection: ratingBinding) {
                ForEach(Array(0...5), id: \.self) { value in
                    Text(verbatim: ratingLabel(value)).tag(value)
                }
            }
        }
    }

    private var tagsSections: some View {
        Group {
            Section {
                DishTagEditor(dish: dish, vocabulary: tagVocabulary, suggestions: suggestedTags)
            } header: {
                Text("Tags")
            } footer: {
                Text(String(localized: "Use tags for diets, occasions, and anything else you want to find again. A few are suggested from the name and ingredients."))
            }

            Section {
                DishTagEditor(dish: dish, vocabulary: collectionVocabulary, kind: .collections)
            } header: {
                Text("Collections")
            } footer: {
                Text(String(localized: "Collections work like cookbooks: browse one from the library. A dish can be in several."))
            }

            Section(String(localized: "Meal type")) {
                FlowLayout(spacing: 8) {
                    ForEach(MealTypeTag.allCases) { tag in
                        chip(tag.localizedName, on: dish.mealTypeTags.contains(tag)) { toggleMealType(tag) }
                    }
                }
            }
        }
    }

    /// Every tag the household already uses, so the editor can autocomplete
    /// instead of letting near-duplicates pile up.
    private var tagVocabulary: [String] {
        DishTag.vocabulary(from: allDishes)
    }

    /// Every collection the household already uses.
    private var collectionVocabulary: [String] {
        DishCollection.usage(fromCollectionLists: allDishes.map(\.collectionNames)).map(\.name)
    }

    private var suggestedTags: [String] {
        DishTagSuggester.suggestions(for: dish, existingVocabulary: tagVocabulary)
    }

    private var ingredientsSection: some View {
        Section(String(localized: "Ingredients")) {
            ForEach(dish.sortedIngredients) { line in
                IngredientRowEditor(line: line)
            }
            .onDelete(perform: deleteIngredients)

            HStack {
                TextField(String(localized: "e.g. 200 g flour"), text: $newIngredientText)
                    .onSubmit(addIngredient)
                Button(String(localized: "Add"), action: addIngredient)
                    .disabled(newIngredientText.trimmingCharacters(in: .whitespaces).isEmpty)
                Button(String(localized: "Paste list"), systemImage: "list.bullet.clipboard") {
                    ingredientPasteText = ""
                    showingIngredientPaste = true
                }
                .buttonStyle(.glass)
            }
            if let ingredientError {
                Text(ingredientError)
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
        }
        .sheet(isPresented: $showingIngredientPaste) {
            NavigationStack {
                Form {
                    Section {
                        TextField(String(localized: "One ingredient per line"), text: $ingredientPasteText, axis: .vertical)
                            .lineLimit(8...18)
                    } footer: {
                        Text(String(localized: "Bullets and numbered prefixes are optional. Commas in quantities stay intact."))
                    }
                }
                .navigationTitle(String(localized: "Paste ingredients"))
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(String(localized: "Cancel")) { showingIngredientPaste = false }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button(String(localized: "Append")) { appendPastedIngredients() }
                            .buttonStyle(.glassProminent)
                    }
                }
            }
        }
    }

    private var recipeSection: some View {
        Section {
            CookingStepsEditor(recipeText: Binding(
                get: { dish.recipeText ?? "" },
                set: { dish.recipeText = $0.isEmpty ? nil : $0 }
            ))
            if !isNew {
                scanRecipeButton
            }
        } header: {
            Text("Recipe")
        } footer: {
            if dish.hasSavedTranslation, let code = dish.translationLanguageCode {
                Text("Saved in \(RecipeLanguage.displayName(for: code)) as well. Changing the recipe here removes that translation.")
            }
        }
    }

    private var scanRecipeSection: some View {
        Section {
            scanRecipeButton
        }
    }

    private var scanRecipeButton: some View {
        Button { showingRecipeScanner = true } label: {
            Label(String(localized: "Scan from photo or PDF"), systemImage: "doc.viewfinder")
        }
    }

    private var sourceSection: some View {
        Section(String(localized: "Source link")) {
            TextField("https://…", text: $sourceURLText)
                #if os(iOS)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                #endif
                .autocorrectionDisabled()
            TextField(String(localized: "Open in app link (optional)"), text: $appLinkURLText)
                #if os(iOS)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                #endif
                .autocorrectionDisabled()
        }
    }

    private func ratingLabel(_ value: Int) -> String {
        value == 0 ? "—" : String(repeating: "★", count: value)
    }

    private var ratingBinding: Binding<Int> {
        Binding(get: { dish.rating }, set: { dish.rating = $0 })
    }

    private var photoRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 12) {
                ForEach(dish.sortedImages) { image in
                    DishThumbnail(image: image, size: 88, cornerRadius: 12)
                        .overlay(alignment: .topTrailing) {
                            Button(role: .destructive) {
                                removeImage(image)
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .symbolRenderingMode(.palette)
                                    .foregroundStyle(.white, .black.opacity(0.5))
                            }
                            .buttonStyle(.plain)
                            .padding(4)
                            .accessibilityLabel(String(localized: "Remove photo"))
                        }
                }

                PhotosPicker(selection: $photoItems, maxSelectionCount: 5, matching: .images) {
                    PlaceholderTile(system: "photo.on.rectangle")
                }
                .buttonStyle(.plain)

                #if os(iOS)
                Button { showingCamera = true } label: {
                    PlaceholderTile(system: "camera")
                }
                .buttonStyle(.plain)
                #endif

                if supportsImagePlayground {
                    Button { showingImagePlayground = true } label: {
                        PlaceholderTile(system: "sparkles")
                    }
                    .buttonStyle(.plain)
                    .disabled(imageConcepts.isEmpty)
                    .accessibilityLabel(String(localized: "Generate an image"))
                }
            }
        }
    }

    /// What Image Playground starts from: the dish's name, plus its main
    /// ingredients so the suggestion looks like the actual meal. Empty when
    /// the dish has no name yet — there'd be nothing to generate from.
    private var imageConcepts: [ImagePlaygroundConcept] {
        let name = dish.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return [] }
        var concepts: [ImagePlaygroundConcept] = [.text(name)]
        let ingredients = dish.sortedIngredients.prefix(5).compactMap { $0.ingredient?.name }
        if !ingredients.isEmpty {
            concepts.append(.extracted(from: ingredients.joined(separator: ", "), title: name))
        }
        return concepts
    }


    private func loadPhotos(_ items: [PhotosPickerItem]) async {
        for item in items {
            if let data = try? await item.loadTransferable(type: Data.self) {
                addImage(ImagePreparation.prepared(from: data))
            }
        }
        photoItems.removeAll()
    }

    private var linkedRecipeURL: URL? {
        let value = sourceURLText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: value),
              url.scheme == "http" || url.scheme == "https" else { return nil }
        return url
    }

    /// Runs the same parser and image downloader as a normal URL import, but
    /// applies only its prepared primary image to the dish being edited.
    private func reloadPhotoFromLinkedRecipe() async {
        guard let url = linkedRecipeURL else { return }
        isReloadingLinkedPhoto = true
        linkedPhotoError = nil
        defer { isReloadingLinkedPhoto = false }

        do {
            let imported = try await RecipeSchemaParser().importRecipe(from: url)
            guard let imageData = imported.imageData else {
                linkedPhotoError = String(localized: "No photo was found on that recipe page.")
                return
            }
            DishBuilder.assignPrimaryImage(imageData, to: dish, context: context)
        } catch {
            linkedPhotoError = error.localizedDescription
        }
    }

    private func addImage(_ data: Data) {
        let count = dish.images?.count ?? 0
        let image = DishImage(data: data, sortIndex: count, isPrimary: count == 0)
        image.dish = dish
        context.insert(image)
    }

    private func removeImage(_ image: DishImage) {
        let wasPrimary = image.isPrimary
        context.delete(image)
        if wasPrimary, let next = dish.sortedImages.first(where: { $0 != image }) {
            next.isPrimary = true
        }
    }

    // MARK: - Tags

    private func chip(_ title: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.subheadline)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(on ? Color.accentColor : Color.gray.opacity(0.18), in: Capsule())
                .foregroundStyle(on ? .white : .primary)
        }
        .buttonStyle(.plain)
    }

    private func toggleMealType(_ tag: MealTypeTag) {
        var set = dish.mealTypeTags
        if set.contains(tag) { set.remove(tag) } else { set.insert(tag) }
        dish.mealTypeTags = set
    }

    // MARK: - Ingredients

    private func addIngredient() {
        let text = newIngredientText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        guard GermanUnitParser.validity(of: text) == .valid else {
            ingredientError = String(localized: "Enter an ingredient name, such as “200 g flour”.")
            return
        }
        let parsed = GermanUnitParser.parse(text)
        let line = DishIngredient(
            canonicalValue: parsed.quantity?.value,
            dimension: parsed.quantity?.dimension,
            displayUnit: parsed.displayUnit,
            isApproximate: parsed.isApproximate,
            note: parsed.note,
            rawText: parsed.rawText,
            sortIndex: dish.sortedIngredients.count
        )
        line.dish = dish
        context.insert(line)
        newIngredientText = ""
        ingredientError = nil
    }

    private func appendPastedIngredients() {
        let drafts = IngredientEntryDrafts.drafts(from: ingredientPasteText)
        let invalid = drafts.filter { GermanUnitParser.validity(of: $0.rawText) != .valid }
        guard invalid.isEmpty else {
            ingredientError = String(localized: "Review the highlighted ingredient lines before adding them.")
            showingIngredientPaste = false
            return
        }
        for draft in drafts {
            newIngredientText = draft.rawText
            addIngredient()
        }
        ingredientPasteText = ""
        showingIngredientPaste = false
    }

    private func deleteIngredients(_ offsets: IndexSet) {
        let lines = dish.sortedIngredients
        for index in offsets where lines.indices.contains(index) {
            context.delete(lines[index])
        }
        for (index, line) in dish.sortedIngredients.enumerated() {
            line.sortIndex = index
        }
    }

    private func upsertIngredient(named rawName: String) -> Ingredient {
        IngredientIdentity.upsert(
            named: rawName,
            household: appState.currentHousehold,
            context: context,
            source: .userConfirmed,
            confidence: 1
        )
    }

    // MARK: - Save / cancel

    private func minutePicker(_ title: String, value: Binding<Int?>) -> some View {
        Picker(title, selection: value) {
            Text(String(localized: "—")).tag(Int?.none)
            ForEach([5, 10, 15, 20, 30, 45, 60, 90, 120], id: \.self) { m in
                Text("\(m) min").tag(Int?.some(m))
            }
        }
    }

    private func save(checkDuplicates: Bool = true) {
        if !newIngredientText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            addIngredient()
            guard ingredientError == nil else { return }
        }
        resolveIngredientIdentities()
        dish.name = dish.name.trimmingCharacters(in: .whitespacesAndNewlines)
        // The Save button is disabled without a name; this is the same rule
        // stated where the write happens, so no other path can slip an
        // unnamed dish into the library.
        guard !dish.name.isEmpty else { return }
        dish.modifiedAt = .now
        if dish.translationSourceSignature != translationBaseline { dish.clearTranslation() }
        let trimmedURL = sourceURLText.trimmingCharacters(in: .whitespacesAndNewlines)
        dish.sourceURLString = trimmedURL.isEmpty ? nil : trimmedURL
        let trimmedAppLink = appLinkURLText.trimmingCharacters(in: .whitespacesAndNewlines)
        dish.deepLinkURLString = trimmedAppLink.isEmpty ? nil : trimmedAppLink
        // A new dish nobody tagged still gets the automatic handful, so
        // filtering by tag is useful from the first recipe on. On an existing
        // dish an empty list is a decision, and stays empty.
        if isNew, dish.tagNames.isEmpty {
            dish.tagNames = DishTag.merge(suggestedTags)
        } else {
            dish.tagNames = DishTag.merge(dish.tagNames)
        }
        dish.collectionNames = DishTag.merge(dish.collectionNames)
        if checkDuplicates, let duplicate = RecipeDuplicateDetector.match(
            name: dish.name, sourceURL: dish.sourceURL, in: allDishes, excluding: dish
        ) {
            duplicateDish = duplicate
            return
        }
        if dish.household == nil { dish.household = appState.currentHousehold }
        do {
            try context.save()
            dismiss()
        } catch {
            // Keep the editor open. A recipe is user-created primary content;
            // dismissing after a failed save makes it look as if it was
            // safely stored and lets a later sync/relaunch lose it.
            saveError = error.localizedDescription
        }
    }

    /// Ingredient identity is a catalogue mutation, so it belongs to the
    /// explicit Save boundary. While typing, rows retain their raw wording
    /// and canonical quantity without creating household-wide records.
    private func resolveIngredientIdentities() {
        for line in dish.sortedIngredients {
            guard let raw = line.rawText?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !raw.isEmpty else { continue }
            let parsed = GermanUnitParser.parse(raw)
            guard GermanUnitParser.validity(of: raw) == .valid else { continue }
            if line.ingredient == nil || line.ingredient?.name != parsed.name {
                line.ingredient = upsertIngredient(named: parsed.name)
            }
        }
    }

    /// Removes a new dish nobody filled in. Deliberately narrow: it asks for
    /// a draft that is still completely empty, so a dish that has so much as
    /// a photo or one ingredient survives being dismissed and can be finished
    /// later.
    private func discardEmptyDraft() {
        guard isNew, !dish.isDeleted, dish.modelContext != nil, dish.isBlankDraft else { return }
        context.delete(dish)
        try? context.save()
    }

    private func cancel() {
        if isNew {
            context.delete(dish)
        } else {
            context.rollback()
        }
        dismiss()
    }
}

private struct PlaceholderTile: View {
    let system: String
    var body: some View {
        RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill(.quaternary)
            .frame(width: 88, height: 88)
            .overlay(Image(systemName: system).font(.title2).foregroundStyle(.secondary))
    }
}

#Preview {
    NavigationStack {
        DishEditorView(dish: Dish(name: "Neues Gericht"), isNew: true)
    }
    .environment(AppState.preview)
    .modelContainer(PreviewData.container)
}

#Preview("Placeholder tiles") {
    HStack(spacing: 12) {
        PlaceholderTile(system: "camera")
        PlaceholderTile(system: "photo.on.rectangle")
    }
    .padding()
}
