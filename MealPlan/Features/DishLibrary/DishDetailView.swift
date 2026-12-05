import SwiftUI
import SwiftData
import AppIntents
import ESADesignKit

@MainActor
struct DishDetailView: View {
    @Bindable var dish: Dish
    var onClose: (() -> Void)? = nil
    @Environment(AppState.self) private var appState
    @Environment(\.modelContext) private var context
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.dismiss) private var dismiss
    @Query private var allDishes: [Dish]

    @State private var targetServings: Int = 0
    @State private var showingEditor = false
    @State private var showingPlanSheet = false
    @State private var showingRecipeFinder = false
    @State private var showingCookingMode = false
    @State private var showingShareSheet = false
    @State private var confirmingDelete = false
    @State private var showingVariantPicker = false
    @State private var editingVariant: Dish?
    @State private var editingNutritionFor: Ingredient?
    @State private var substitutingLine: DishIngredient?
    @State private var showingTranslation = false
    @State private var confirmingRefresh = false
    @State private var isRefreshingRecipe = false
    @State private var refreshError: String?
    @State private var pendingRefresh: RecipeExtractionResult?
    @State private var showingRefreshBrowser = false
    @State private var showingRefreshSourceEditor = false
    @State private var refreshSourceText = ""
    /// Whether the saved translation is the wording on screen. Starts from
    /// what this device reads (see `Dish.prefersTranslation`) and is a
    /// per-visit choice after that — switching to the original is a glance at
    /// the cook's own words, not a change to the recipe.
    @State private var showsTranslation = false

    init(dish: Dish, onClose: (() -> Void)? = nil) {
        self._dish = Bindable(wrappedValue: dish)
        self.onClose = onClose
        let householdID = dish.household?.uuid ?? UUID()
        self._allDishes = Query(FetchDescriptor<Dish>(
            predicate: #Predicate { $0.household?.uuid == householdID },
            sortBy: [SortDescriptor(\Dish.name)]
        ))
    }

    private var scaler: ServingScaler {
        ServingScaler(
            baseServings: dish.servings,
            targetServings: max(1, targetServings),
            system: appState.unitSystem,
            roundsAmounts: appState.roundsDisplayedAmounts
        )
    }

    private var refreshableSourceURL: URL? {
        guard let url = dish.sourceURL,
              url.scheme?.lowercased() == "http" || url.scheme?.lowercased() == "https" else { return nil }
        return url
    }

    var body: some View {
        detailWithDialogs
    }

    private var detailContent: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                #if os(iOS)
                FullPageScreenshotBridge()
                    .frame(width: 0, height: 0)
                    .accessibilityHidden(true)
                #endif

                if !usesCoverHero {
                    imageStrip
                }

                if dish.needsReview {
                    Label(String(localized: "Imported automatically — please check the details."),
                          systemImage: "exclamationmark.triangle.fill")
                        .font(.subheadline)
                        .foregroundStyle(.orange)
                }

                translationBanner
                tagRow
                timeRow
                Divider()
                ingredientsSection

                if appState.showsNutritionEstimates {
                    Divider()
                    NutritionSummaryView(dish: dish, targetServings: max(1, targetServings))
                }

                if let recipe = dish.displayRecipeText(translated: showsTranslation), !recipe.isEmpty {
                    section(String(localized: "How to make it")) {
                        Text(recipe)
                    }
                } else if !appState.isGuest {
                    findRecipePrompt
                }

                if let url = dish.sourceURL {
                    Link(destination: url) {
                        Label(url.host() ?? url.absoluteString, systemImage: "safari")
                    }
                }
                if let deepLink = dish.deepLinkURL {
                    Link(destination: deepLink) {
                        Label(appLinkLabel, systemImage: "arrow.up.forward.app")
                    }
                }

                variantsSection
                statsSection
            }
            .padding(MacLayout.gutter)
        }
    }

    private var configuredDetail: some View {
        detailContent
        .navigationTitle(displayedName)
        #if MEALPLAN_ENABLE_OS27_APP_INTENTS
        .appEntityIdentifier(EntityIdentifier(for: DishEntity.self, identifier: dish.uuid))
        #endif
        #if os(iOS)
        .navigationBarTitleDisplayMode(usesCoverHero ? .inline : .large)
        #endif
        .coverHero(
            imageData: dish.primaryImageData,
            title: displayedName,
            enabled: usesCoverHero
        )
        .ignoresSafeArea(.all, edges: usesCoverHero ? .top : [])
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                if !dish.sortedIngredients.isEmpty || !(dish.recipeText ?? "").isEmpty {
                    Button(String(localized: "Cook"), systemImage: "frying.pan") {
                        showingCookingMode = true
                    }
                }
                Button(String(localized: "Plan"), systemImage: "calendar.badge.plus") {
                    showingPlanSheet = true
                }
            }
            ToolbarItemGroup(placement: .secondaryAction) {
                Button(String(localized: "Share recipe…"), systemImage: "square.and.arrow.up") {
                    showingShareSheet = true
                }
                Button(String(localized: "Edit"), systemImage: "pencil") { showingEditor = true }
                if !appState.isGuest, refreshableSourceURL != nil {
                    Button(String(localized: "Refresh recipe"), systemImage: "arrow.clockwise") {
                        confirmingRefresh = true
                    }
                    .disabled(isRefreshingRecipe)
                }
                if !appState.isGuest {
                    Button(String(localized: "Save as new variant"), systemImage: "square.on.square") {
                        addVariant()
                    }
                    Button(String(localized: "Group with another dish"), systemImage: "link") {
                        showingVariantPicker = true
                    }
                }
                Button(String(localized: "Translate…"), systemImage: "translate") {
                    showingTranslation = true
                }
                Button(String(localized: "Delete recipe"), systemImage: "trash", role: .destructive) {
                    confirmingDelete = true
                }
            }
        }
        .onAppear {
            if targetServings == 0 { targetServings = dish.yieldIsPieces ? dish.servings : appState.standardServings }
            showsTranslation = dish.prefersTranslation
        }
        // Backs the Dish menu. It is the only publisher of this value, so the
        // whole menu greys out as soon as no recipe is open.
        .focusedSceneValue(\.dishCommands, dishCommands)
    }

    private var detailWithSheets: some View {
        configuredDetail
        .detailPresentation(isPresented: $showingEditor, route: .editRecipe(dish.uuid)) {
            NavigationStack { DishEditorView(dish: dish, isNew: false) }
                .dismissesOnOutsideClick()
        }
        .detailPresentation(isPresented: $showingPlanSheet, route: .planRecipe(dish.uuid)) {
            NavigationStack {
                PlanDishSheet(dish: dish, defaultDate: appState.selectedDate)
            }
            .presentationDetents([.medium])
            .dismissesOnOutsideClick()
        }
        .detailPresentation(isPresented: $showingRecipeFinder, route: .findRecipe(dish.uuid)) {
            NavigationStack { RecipeFinderView(dish: dish) }
                .dismissesOnOutsideClick()
        }
        .detailPresentation(isPresented: $showingCookingMode, route: .cookRecipe(dish.uuid)) {
            NavigationStack { CookingModeView(dish: dish) }
                .environment(appState)
                .dismissesOnOutsideClick()
        }
        .sheet(isPresented: $showingShareSheet) {
            // The PDF and text start from what is on screen: the servings the
            // stepper is set to, in the language the recipe is shown in.
            RecipeShareSheet(dish: dish, servings: max(1, targetServings), translated: showsTranslation)
                .environment(appState)
                .dismissesOnOutsideClick()
        }
        .detailPresentation(isPresented: $showingVariantPicker, route: .groupVariants(dish.uuid)) {
            NavigationStack {
                DishVariantPickerView(dish: dish)
            }
            .dismissesOnOutsideClick()
        }
        .detailPresentation(item: $editingVariant, route: { .newRecipe($0.uuid) }) { variant in
            NavigationStack { DishEditorView(dish: variant, isNew: true) }
                .dismissesOnOutsideClick()
        }
        .sheet(item: $editingNutritionFor) { ingredient in
            NavigationStack { IngredientNutritionEditor(ingredient: ingredient) }
                .dismissesOnOutsideClick()
        }
        .sheet(item: $pendingRefresh) { result in
            RecipeRefreshPreview(
                result: result,
                dish: dish,
                onApply: { recipe, selection in
                    do {
                        try DishBuilder.refresh(recipe, to: dish, context: context, selection: selection)
                        pendingRefresh = nil
                    } catch let error as DishBuilder.RefreshError {
                        refreshError = error.localizedDescription
                    } catch {
                        refreshError = String(localized: "The refreshed recipe could not be saved. Your existing recipe was kept. Try again.")
                    }
                },
                onCancel: { pendingRefresh = nil }
            )
        }
        .sheet(isPresented: $showingRefreshBrowser) {
            NavigationStack {
                RecipeFinderView(
                    dish: dish,
                    initialURL: URL(string: refreshSourceText) ?? refreshableSourceURL,
                    refreshesExisting: true
                )
            }
            .dismissesOnOutsideClick()
        }
        .sheet(isPresented: $showingRefreshSourceEditor) {
            RecipeSourceEditorView(initialText: refreshSourceText) { url in
                refreshSourceText = url.absoluteString
                showingRefreshSourceEditor = false
                Task { await refreshRecipe(from: url) }
            }
            .dismissesOnOutsideClick()
        }
        .sheet(item: $substitutingLine) { line in
            NavigationStack { IngredientSubstitutionSheet(line: line) }
                .dismissesOnOutsideClick()
        }
        .detailPresentation(isPresented: $showingTranslation, route: .translateRecipe(dish.uuid)) {
            NavigationStack { RecipeTranslationSheet(dish: dish) }
                .environment(appState)
                .dismissesOnOutsideClick()
        }
        // A translation saved (or removed) in the sheet decides what the
        // recipe opens as from here on.
        .onChange(of: dish.translationLanguageCode) { _, _ in
            showsTranslation = dish.prefersTranslation
        }
    }

    private var detailWithDialogs: some View {
        detailWithSheets
        .confirmationDialog(
            String(localized: "Delete “\(dish.name)”?"),
            isPresented: $confirmingDelete,
            titleVisibility: .visible
        ) {
            Button(role: .destructive, action: deleteRecipe) {
                Text("Delete recipe")
            }
            Button(role: .cancel, action: {}) {
                Text("Cancel")
            }
        }
        .confirmationDialog(
            String(localized: "Fetch the latest recipe?"),
            isPresented: $confirmingRefresh,
            titleVisibility: .visible
        ) {
            Button(String(localized: "Refresh recipe")) {
                Task { await refreshRecipe(from: refreshableSourceURL) }
            }
            Button(String(localized: "Cancel"), role: .cancel) {}
        } message: {
            Text("MealPlan will fetch the source and show a review of the changes. Your saved recipe stays unchanged until you apply selected updates.")
        }
        .alert(
            String(localized: "Couldn’t refresh recipe"),
            isPresented: Binding(get: { refreshError != nil }, set: { if !$0 { refreshError = nil } })
        ) {
            Button(String(localized: "Try again")) {
                let url = URL(string: refreshSourceText) ?? refreshableSourceURL
                Task { await refreshRecipe(from: url) }
            }
            Button(String(localized: "Edit source")) {
                refreshSourceText = refreshSourceText.isEmpty
                    ? refreshableSourceURL?.absoluteString ?? ""
                    : refreshSourceText
                showingRefreshSourceEditor = true
            }
            Button(String(localized: "Open website")) {
                refreshSourceText = refreshSourceText.isEmpty
                    ? refreshableSourceURL?.absoluteString ?? ""
                    : refreshSourceText
                showingRefreshBrowser = true
            }
            Button(String(localized: "OK"), role: .cancel) {}
        } message: {
            Text(refreshError ?? "")
        }
    }

    /// What the Dish menu offers for this recipe. The optional actions mirror
    /// the toolbar's own conditions, so a menu item is grey exactly when the
    /// matching button is missing.
    private var dishCommands: DishCommands {
        var commands = DishCommands(
            plan: { showingPlanSheet = true },
            edit: { showingEditor = true },
            translate: { showingTranslation = true },
            shareRecipe: { showingShareSheet = true },
            delete: { confirmingDelete = true }
        )
        if !dish.sortedIngredients.isEmpty || !(dish.recipeText ?? "").isEmpty {
            commands.cook = { showingCookingMode = true }
        }
        // "Find a recipe" only makes sense while there isn't one yet, and only
        // with a name to search for.
        if !appState.isGuest,
           (dish.recipeText ?? "").isEmpty,
           !dish.name.trimmingCharacters(in: .whitespaces).isEmpty {
            commands.findRecipe = { showingRecipeFinder = true }
        }
        if !appState.isGuest {
            commands.saveAsVariant = { addVariant() }
            commands.groupWithDish = { showingVariantPicker = true }
        }
        return commands
    }

    /// The dish's name in whichever language is on screen.
    private var displayedName: String {
        let name = dish.displayName(translated: showsTranslation)
        return name.isEmpty ? String(localized: "Untitled dish") : name
    }

    /// Present only once a translation has been saved: it says which wording
    /// is on screen and switches to the other one.
    @ViewBuilder
    private var translationBanner: some View {
        if dish.hasSavedTranslation, let code = dish.translationLanguageCode {
            HStack {
                Label(
                    showsTranslation
                        ? String(localized: "Translated to \(RecipeLanguage.displayName(for: code))")
                        : String(localized: "Original recipe"),
                    systemImage: "translate"
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                Spacer()
                Button(
                    showsTranslation
                        ? String(localized: "Show original")
                        : String(localized: "Show translation")
                ) {
                    showsTranslation.toggle()
                }
                .font(.caption)
                .buttonStyle(.bordered)
            }
        }
    }

    private var appLinkLabel: String {
        guard let app = dish.importedSourceApp?.trimmingCharacters(in: .whitespacesAndNewlines),
              !app.isEmpty else { return String(localized: "Open in app") }
        return String(localized: "Open in \(app)")
    }

    /// Mirrors the compact detail presentation in Game Collector: a recipe's
    /// primary photo becomes the zooming backdrop, while wider layouts retain
    /// the existing photo strip.
    private var usesCoverHero: Bool {
        dish.primaryImageData != nil && horizontalSizeClass == .compact
    }

    /// Shown in place of the recipe when there isn't one yet.
    private var findRecipePrompt: some View {
        section(String(localized: "How to make it")) {
            VStack(alignment: .leading, spacing: 10) {
                Text("No recipe yet. Search the web and save one straight onto this dish.")
                    .foregroundStyle(.secondary)
                Button(String(localized: "Find a recipe"), systemImage: "magnifyingglass") {
                    showingRecipeFinder = true
                }
                .buttonStyle(.borderedProminent)
                .disabled(dish.name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
    }

    // MARK: - Sections

    @ViewBuilder
    private var imageStrip: some View {
        let images = dish.sortedImages
        if images.isEmpty {
            DishThumbnail(dish: dish, size: 160, cornerRadius: 20)
        } else {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ForEach(images) { image in
                        DishThumbnail(image: image, size: 200, cornerRadius: 20)
                    }
                }
            }
        }
    }

    private var tagRow: some View {
        WrapHStack(spacing: 8) {
            if dish.isFavorite {
                badge(String(localized: "Favorite"), system: "heart.fill", tint: .pink)
            }
            if dish.rating > 0 {
                badge(String(repeating: "★", count: dish.rating), system: "star.fill", tint: .yellow)
            }
            ForEach(dish.sortedCollectionNames, id: \.self) { name in
                badge(name, system: "books.vertical", tint: .indigo)
                    .accessibilityLabel(String(localized: "Collection \(name)"))
            }
            ForEach(dish.sortedTagNames, id: \.self) { tag in
                badge(tag, system: "tag", tint: .teal)
            }
            ForEach(Array(dish.mealTypeTags).sorted(by: { $0.rawValue < $1.rawValue })) { tag in
                badge(tag.localizedName, system: "circle.fill", tint: .accentColor)
            }
            if let season = dish.season {
                badge(season.localizedName, system: "leaf", tint: .brown)
            }
        }
    }

    @ViewBuilder
    private var timeRow: some View {
        HStack(spacing: 20) {
            if let prep = dish.prepTimeMinutes {
                metric(String(localized: "Prep"), UnitConversion.duration(minutes: prep))
            }
            if let cook = dish.cookTimeMinutes {
                metric(String(localized: "Cook"), UnitConversion.duration(minutes: cook))
            }
            metric(String(localized: "Recipe"), dish.yieldText)
        }
    }

    private var ingredientsSection: some View {
        section(String(localized: "Ingredients")) {
            HStack {
                Text(String(localized: "For"))
                Stepper(value: $targetServings, in: 1...50) {
                    Text("\(max(1, targetServings)) \(dish.yieldUnitLabel)")
                        .monospacedDigit()
                }
                if targetServings != dish.servings {
                    Button(String(localized: "Original yield: \(dish.yieldText)")) { targetServings = dish.servings }
                        .font(.footnote)
                }
            }
            .padding(.bottom, 4)

            if dish.sortedIngredients.isEmpty {
                Text(String(localized: "No ingredients added yet."))
                    .foregroundStyle(.secondary)
            } else {
                ForEach(dish.sortedIngredients) { line in
                    ingredientRow(line)
                    if let note = line.displayNote(translated: showsTranslation),
                       !note.isEmpty, line.quantity != nil {
                        Text(note)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    /// One ingredient of the recipe, with a long press to make it something the
    /// family always has at home — a staple is left off the shopping list when
    /// it's rebuilt from the plan. The full list lives in Household ▸ Pantry
    /// staples.
    @ViewBuilder
    private func ingredientRow(_ line: DishIngredient) -> some View {
        let row = HStack(alignment: .firstTextBaseline) {
            Text(line.displayName(translated: showsTranslation) ?? "—")
            if line.ingredient?.isPantryStaple == true {
                Image(systemName: "shippingbox")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .accessibilityLabel(String(localized: "Pantry staple"))
            }
            Spacer()
            if let amount = scaler.amountText(for: line) {
                Text(amount)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        }
        .padding(.vertical, 2)

        if !appState.isGuest, let ingredient = line.ingredient {
            row.contextMenu {
                if ingredient.isPantryStaple {
                    Button {
                        setStaple(ingredient, false)
                    } label: {
                        Label(String(localized: "Not a staple"), systemImage: "minus.circle")
                    }
                } else {
                    Button {
                        setStaple(ingredient, true)
                    } label: {
                        Label(String(localized: "Usually have this"), systemImage: "shippingbox")
                    }
                }
                if appState.showsNutritionEstimates {
                    Divider()
                    Button {
                        editingNutritionFor = ingredient
                    } label: {
                        Label(String(localized: "Nutrition values…"), systemImage: "chart.bar.doc.horizontal")
                    }
                }
                if IngredientSubstitutionSuggester.isAvailable {
                    Divider()
                    Button {
                        substitutingLine = line
                    } label: {
                        Label(String(localized: "Suggest substitutes…"), systemImage: "arrow.triangle.swap")
                    }
                }
            }
        } else {
            row
        }
    }

    private func setStaple(_ ingredient: Ingredient, _ isStaple: Bool) {
        ingredient.isPantryStaple = isStaple
        try? context.save()
    }

    /// Other takes on the same dish. Present only once there is a group —
    /// until then the toolbar's "Save as new variant" is the way in.
    @ViewBuilder
    private var variantsSection: some View {
        let siblings = DishVariants.siblings(of: dish, in: allDishes)
        if !siblings.isEmpty {
            section(String(localized: "Other variants of \(dish.variantGroupDisplayName)")) {
                ForEach(siblings) { sibling in
                    NavigationLink(value: sibling) {
                        HStack(spacing: 12) {
                            DishThumbnail(dish: sibling, size: 44, cornerRadius: 10)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(sibling.name)
                                if let minutes = sibling.totalTimeMinutes {
                                    Text(UnitConversion.duration(minutes: minutes))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption)
                                .foregroundStyle(.tertiary)
                        }
                    }
                    .buttonStyle(.plain)
                    .padding(.vertical, 4)
                }
                if !appState.isGuest {
                    Button(String(localized: "Remove from group"), systemImage: "minus.circle") {
                        DishVariants.leaveGroup(dish, in: allDishes)
                        try? context.save()
                    }
                    .font(.subheadline)
                    .padding(.top, 4)
                }
            }
        }
    }

    private var statsSection: some View {
        section(String(localized: "History")) {
            LabeledContent(String(localized: "Times cooked"), value: "\(dish.usageCount)")
            if let last = dish.lastUsedDate {
                LabeledContent(String(localized: "Last cooked"),
                               value: last.formatted(date: .abbreviated, time: .omitted))
            } else {
                LabeledContent(String(localized: "Last cooked"), value: String(localized: "Never"))
            }
            LabeledContent(String(localized: "Added"),
                           value: dish.dateCreated.formatted(date: .abbreviated, time: .omitted))
        }
    }

    // MARK: - Building blocks

    private func section(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        RecipeSection(title, content: content)
    }

    private func badge(_ text: String, system: String, tint: Color) -> some View {
        RecipeBadge(text, systemImage: system, tint: tint)
    }

    private func metric(_ label: String, _ value: String) -> some View {
        RecipeMetric(label, value)
    }

    /// Copies this dish so the cook can change the copy freely. Both end up in
    /// the same variant group.
    private func addVariant() {
        editingVariant = DishBuilder.duplicateAsVariant(of: dish, context: context)
    }

    private func refreshRecipe(from url: URL?) async {
        guard let url else {
            refreshError = String(localized: "Add a valid recipe website link before refreshing.")
            return
        }
        refreshSourceText = url.absoluteString
        isRefreshingRecipe = true
        defer { isRefreshingRecipe = false }

        do {
            let result = try await RecipeSchemaParser().importExtraction(from: url)
            guard result.outcome != .failed else {
                refreshError = result.warnings.first
                    ?? RecipeImportError.noRecipeFound.localizedDescription
                return
            }
            pendingRefresh = result
        } catch {
            refreshError = (error as? LocalizedError)?.errorDescription
                ?? String(localized: "The recipe could not be loaded. Your existing recipe was kept.")
        }
    }

    private func deleteRecipe() {
        context.delete(dish)
        try? context.save()
        SharedStore.reloadWidgets()
        if let onClose {
            onClose()
        } else {
            dismiss()
        }
    }
}

/// A very small flow layout for badges.
@MainActor
struct WrapHStack<Content: View>: View {
    var spacing: CGFloat = 8
    @ViewBuilder var content: Content

    var body: some View {
        FlowLayout(spacing: spacing) { content }
    }
}

struct FlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x + size.width > maxWidth, x > 0 {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
        return CGSize(width: maxWidth == .infinity ? x : maxWidth, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let maxWidth = bounds.width
        var x: CGFloat = bounds.minX, y: CGFloat = bounds.minY, rowHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x + size.width > bounds.minX + maxWidth, x > bounds.minX {
                x = bounds.minX
                y += rowHeight + spacing
                rowHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y), anchor: .topLeading, proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

#Preview {
    NavigationStack {
        DishDetailView(dish: PreviewData.household.dishes?.first(where: { $0.name.contains("Pfann") }) ?? Dish(name: "Test"))
    }
    .environment(AppState.preview)
    .modelContainer(PreviewData.container)
}

#Preview("Badge wrap") {
    WrapHStack {
        ForEach(DietaryTag.allCases) { tag in
            Label(tag.localizedName, systemImage: tag.symbolName)
                .font(.caption)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(.quaternary, in: Capsule())
        }
    }
    .padding()
}
