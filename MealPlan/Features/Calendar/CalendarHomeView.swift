import SwiftUI
import SwiftData
import Observation

struct ExportedPDF: Identifiable { let id = UUID(); let url: URL }

@MainActor
struct CalendarHomeView: View {
    @Environment(AppState.self) private var appState
    /// Whether the surrounding `PlanView` has room for its dish list, so the
    /// Plan toolbar — composed only here — can offer the show/hide button.
    /// A plain `Bool` on purpose: it changes only when the layout crosses the
    /// split threshold, so resizing the divider doesn't re-run the calendar.
    var supportsDishSidebar = false

    var body: some View {
        let householdID = appState.currentHousehold?.uuid
        CalendarHomeContent(householdID: householdID, supportsDishSidebar: supportsDishSidebar)
            .id(householdID)
    }
}

@MainActor
private struct CalendarHomeContent: View {
    @Environment(AppState.self) private var appState
    @Environment(PurchaseManager.self) private var purchaseManager
    @Environment(\.modelContext) private var context
    @Query private var mealTypes: [MealType]
    let householdID: UUID?
    let supportsDishSidebar: Bool
    /// Shared with `PlanView`, which lays the dish list out from the same key.
    @AppStorage("plan.showsDishSidebar") private var showsDishSidebar = true
    /// The Monday-based week sitting at the top of the plan. Written by the
    /// scroll view only when it actually changes weeks, so ordinary scrolling
    /// no longer re-runs this body — and with it the week grouping over every
    /// planned meal in the store.
    @State private var focusWeek = CalendarPaginator.normalizedWeek(of: .now)
    @State private var showingDatePicker = false
    @State private var jumpTarget: Date?
    @State private var savingTemplateWeek: Date?
    @State private var applyingTemplateWeek: Date?
    @State private var printingWeek: Date?
    @State private var showingPaywall = false
    @State private var showingMealsSettings = false
    @State private var showingShareImages = false
    @State private var showingMenus = false
    /// Kept separate from `AppState`: day visibility changes rapidly during a
    /// scroll and only the small week strip needs to observe them. If this
    /// lives on the app state, every change invalidates the whole calendar.
    @State private var visibilityTracker = PlanVisibilityTracker()
    /// First day of the week shown in the strip above the plan. Follows the
    /// user's locale, unlike the Monday-based week sections below it.
    @State private var stripWeekStart: Date = Date.now.startOfWeek(calendar: .current)
    /// The same window drives both the lazy sections and the query below. A
    /// store-wide entry query defeats lazy scrolling even when the stack only
    /// builds a handful of weeks.
    @State private var paginator = CalendarPaginator()
    @State private var entrySnapshots = CalendarEntrySnapshotStore()

    init(householdID: UUID?, supportsDishSidebar: Bool) {
        self.householdID = householdID
        self.supportsDishSidebar = supportsDishSidebar
        let scopedHouseholdID = householdID ?? UUID()
        _mealTypes = Query(FetchDescriptor<MealType>(
            predicate: #Predicate { $0.household?.uuid == scopedHouseholdID },
            sortBy: [SortDescriptor(\MealType.sortOrder), SortDescriptor(\MealType.name)]
        ))
    }

    var body: some View {
        VStack(spacing: 0) {
            if let latestFreeDate = purchaseManager.latestPlanningDate() {
                Button { showingPaywall = true } label: {
                    Label {
                        Text(String(localized: "Free planning through \(latestFreeDate.formatted(date: .abbreviated, time: .omitted)). Unlock for later dates."))
                    } icon: {
                        Image(systemName: "lock.open")
                    }
                    .font(.caption)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, MacLayout.gutter)
                    .padding(.vertical, 7)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .background(.bar)
            }

            // Moving a meal is a long press and a drag — nothing on a card
            // says so. Above the plan rather than on a card, since the tip is
            // about every meal and also points at the strip up here.
            if !appState.isGuest {
                InlineTip(
                    tip: MoveMealTip(),
                    padding: EdgeInsets(top: 8, leading: MacLayout.gutter, bottom: 8, trailing: MacLayout.gutter)
                )
            }

            LoadedMealPlanEntriesView(
                range: paginator.queryRange,
                householdID: householdID,
                snapshotStore: entrySnapshots
            )
            .equatable()
            .id(paginator.queryWindowID)
            .frame(width: 0, height: 0)

            TrackedWeekStrip(
                weekStart: $stripWeekStart,
                selectedDate: appState.selectedDate,
                visibilityTracker: visibilityTracker,
                entries: entrySnapshots.entries(forStripWeek: stripWeekStart),
                mealTypes: mealTypes,
                onDropDish: { references, day in drop(references, on: day) },
                isPickingDate: $showingDatePicker,
                onJumpToDate: { goTo($0) }
            ) { day in
                goTo(day)
            }
            .padding(.horizontal, MacLayout.gutter)
            .padding(.top, 4)
            .padding(.bottom, 8)
            .background(.bar)

            Divider()
            plan(entriesByWeek: entrySnapshots.entriesByWeek)
        }
        .onAppear { goTo(appState.selectedDate) }
        .onChange(of: appState.selectedDate) { _, date in
            goTo(date)
        }
        // The Plan menu only works while the calendar is on screen; switching
        // to another section drops this value and greys the menu out.
        .focusedSceneValue(\.planCommands, PlanCommands(
            goToToday: { goTo(.now) },
            jumpToDate: { showingDatePicker = true },
            goToPreviousWeek: { goTo(appState.selectedDate.adding(days: -7)) },
            goToNextWeek: { goTo(appState.selectedDate.adding(days: 7)) },
            saveWeekAsTemplate: { savingTemplateWeek = focusWeek },
            applyTemplate: { applyingTemplateWeek = focusWeek },
            printPlan: { printingWeek = focusWeek }
        ))
    }

    /// The scrolling list of week sections below the week strip.
    private func plan(entriesByWeek: [Date: [MealPlanEntrySnapshot]]) -> some View {
        // Grouped once per query change in `LoadedMealPlanEntriesView`, not
        // here: this body also re-runs whenever the focused week changes.
        PlanScrollView(
            paginator: paginator,
            entriesByWeek: entriesByWeek,
            mealTypes: mealTypes,
            jumpTarget: $jumpTarget,
            onDayVisibilityChange: { visible, dayID in
                visibilityTracker.setDayVisible(visible, id: dayID)
            },
            onFocusWeekChange: { week in
                focusWeek = week
                let localeWeek = week.startOfWeek(calendar: .current)
                if localeWeek != stripWeekStart { stripWeekStart = localeWeek }
            }
        )
        .navigationTitle(AppSection.plan.title)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        // Keep the native Today/More toolbar items, but let the calendar show
        // through the navigation-bar background as the plan scrolls.
        .toolbarBackgroundVisibility(.hidden, for: .navigationBar)
        #endif
        // The only place the Plan toolbar is composed: one More menu, plus the
        // dish-list toggle as its own button so it never ends up in overflow.
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Button(String(localized: "Today")) { goTo(.now) }
            }
            ToolbarItem(placement: .primaryAction) {
                moreMenu
            }
            if supportsDishSidebar {
                ToolbarSpacer(.fixed, placement: .primaryAction)
                ToolbarItem(placement: .primaryAction) {
                    dishListToggle
                }
            }
        }
        .detailPresentation(
            item: Binding(get: { savingTemplateWeek.map { IdentifiableDate(date: $0) } },
                          set: { savingTemplateWeek = $0?.date }),
            route: { .saveWeekTemplate($0.date) }
        ) { wrapper in
            SaveTemplateSheet(weekStart: wrapper.date)
                .dismissesOnOutsideClick()
        }
        .detailPresentation(
            item: Binding(get: { applyingTemplateWeek.map { IdentifiableDate(date: $0) } },
                          set: { applyingTemplateWeek = $0?.date }),
            route: { .applyWeekTemplate($0.date) }
        ) { wrapper in
            ApplyTemplateSheet(targetWeekStart: wrapper.date)
                .dismissesOnOutsideClick()
        }
        .detailPresentation(
            item: Binding(get: { printingWeek.map { IdentifiableDate(date: $0) } },
                          set: { printingWeek = $0?.date }),
            route: { .printPlan($0.date) }
        ) { wrapper in
            PrintPlanSheet(referenceWeek: wrapper.date)
                .dismissesOnOutsideClick()
        }
        .detailPresentation(isPresented: $showingPaywall, route: .unlock) {
            PaywallView()
                .dismissesOnOutsideClick()
        }
        .detailPresentation(isPresented: $showingMealsSettings, route: .configureMeals) {
            NavigationStack {
                MealsSettingsView()
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button(String(localized: "Done")) { showingMealsSettings = false }
                        }
                    }
            }
            .dismissesOnOutsideClick()
        }
        .sheet(isPresented: $showingMenus) {
            NavigationStack {
                MealMenusView(initialDate: appState.selectedDate, householdID: householdID)
            }
            .dismissesOnOutsideClick()
        }
        .sheet(isPresented: $showingShareImages) {
            NavigationStack {
                MealShareGalleryView(initialDate: appState.selectedDate)
            }
            .dismissesOnOutsideClick()
        }
        .overlay(alignment: .bottom) {
            if let offer = appState.undoOffer {
                UndoBanner(offer: offer) { appState.undoOffer = nil }
                    .padding()
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.snappy, value: appState.undoOffer?.id)
    }

    private var moreMenu: some View {
        Menu {
            Section {
                Button(String(localized: "Share Images"), systemImage: "photo.stack") {
                    showingShareImages = true
                }
                Button(String(localized: "Print plan…"), systemImage: "printer") {
                    printingWeek = focusWeek
                }
            }
            Section {
                Button(String(localized: "Reusable menus"), systemImage: "square.stack.3d.up") {
                    showingMenus = true
                }
                .accessibilityHint(String(localized: "Opens reusable dish menus"))
                Button(String(localized: "Save week as template"), systemImage: "square.and.arrow.down") {
                    savingTemplateWeek = focusWeek
                }
                Button(String(localized: "Apply a template…"), systemImage: "square.on.square.dashed") {
                    applyingTemplateWeek = focusWeek
                }
            }
            Section {
                Button(String(localized: "Configure meals…"), systemImage: "fork.knife") {
                    showingMealsSettings = true
                }
            }
        } label: {
            Label(String(localized: "More"), systemImage: "ellipsis")
        }
    }

    private var dishListToggle: some View {
        let title = showsDishSidebar
            ? String(localized: "Hide dish list")
            : String(localized: "Show dish list")
        return Button {
            withAnimation(.snappy) { showsDishSidebar.toggle() }
        } label: {
            Label(title, systemImage: "sidebar.trailing")
        }
        .help(title)
    }

    /// A meal dragged onto the week strip moves to that day and keeps the meal
    /// it was planned in; the plan then scrolls there so the move is visible.
    /// This is how a meal reaches a week that isn't on screen — the plan only
    /// scrolls under a drag on iOS, and not at all on the Mac.
    private func drop(_ references: [DishReference], on day: Date) -> Bool {
        guard !appState.isGuest, let reference = references.first else { return false }
        guard purchaseManager.canPlan(on: day) else {
            showingPaywall = true
            return false
        }
        let accepted = MealPlanner.drop(
            reference, onto: day, mealKey: nil,
            household: appState.currentHousehold,
            memberName: appState.currentMemberName,
            context: context
        )
        if accepted {
            MealPlanTips.recordAcceptedDrop(reference)
            goTo(day)
        }
        return accepted
    }

    private func goTo(_ date: Date) {
        let day = date.startOfDay
        appState.selectedDate = day
        stripWeekStart = day.startOfWeek(calendar: .current)
        focusWeek = CalendarPaginator.normalizedWeek(of: day)
        // `PlanScrollView` owns the paginator, so it loads the week and does
        // the scrolling; this only says where to go.
        jumpTarget = day
    }

}

/// One bounded SwiftData query feeds the strip and the currently loaded lazy
/// sections. Rebuilding this view when the paginator grows changes the query
/// predicate, so SwiftData never observes the entire meal-plan history.
@MainActor
private struct LoadedMealPlanEntriesView: View, Equatable {
    let range: DateInterval
    let householdID: UUID?
    let snapshotStore: CalendarEntrySnapshotStore
    @Query private var models: [MealPlanEntry]

    init(range: DateInterval, householdID: UUID?, snapshotStore: CalendarEntrySnapshotStore) {
        self.range = range
        self.householdID = householdID
        self.snapshotStore = snapshotStore
        let start = range.start
        let end = range.end
        let scopedHouseholdID = householdID ?? UUID()
        _models = Query(FetchDescriptor<MealPlanEntry>(
            predicate: #Predicate { entry in
                entry.date >= start && entry.date < end && entry.household?.uuid == scopedHouseholdID
            },
            sortBy: [SortDescriptor(\MealPlanEntry.date), SortDescriptor(\MealPlanEntry.sortIndex)]
        ))
    }

    var body: some View {
        Color.clear
            .task(id: revision) {
                // The live models stop here. Everything below this boundary
                // renders immutable values and cannot fault a relationship
                // while a lazy card is being constructed.
                snapshotStore.update(with: models.map(MealPlanEntrySnapshot.init))
                MealPlanTips.updatePlannedMealCount(models.count)
            }
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.range.start == rhs.range.start
            && lhs.range.end == rhs.range.end
            && lhs.householdID == rhs.householdID
            && lhs.snapshotStore === rhs.snapshotStore
    }

    private var revision: PlanEntryRenderRevision {
        PlanEntryRenderRevision(entries: models)
    }
}

/// The loaded window's meals, grouped by Monday-based week. Written only
/// when the grouped value actually differs, so refetching a window whose
/// meals didn't change (or only gained weeks nobody has seen yet) leaves the
/// sections on screen alone.
@Observable
@MainActor
final class CalendarEntrySnapshotStore {
    private(set) var entriesByWeek: [Date: [MealPlanEntrySnapshot]] = [:]

    func update(with entries: [MealPlanEntrySnapshot]) {
        let grouped = Self.group(entries)
        if grouped != entriesByWeek { entriesByWeek = grouped }
    }

    /// The meals the strip needs: its week follows the locale, so it can
    /// start on a Sunday and span two Monday-based weeks.
    func entries(forStripWeek weekStart: Date) -> [MealPlanEntrySnapshot] {
        let first = CalendarPaginator.normalizedWeek(of: weekStart)
        let last = CalendarPaginator.normalizedWeek(of: weekStart.adding(days: 6))
        let firstEntries = entriesByWeek[first] ?? []
        guard last != first else { return firstEntries }
        return firstEntries + (entriesByWeek[last] ?? [])
    }

    nonisolated static func group(_ entries: [MealPlanEntrySnapshot]) -> [Date: [MealPlanEntrySnapshot]] {
        Dictionary(grouping: entries) { CalendarPaginator.normalizedWeek(of: $0.date) }
    }
}

/// Compact invalidation digest for the bounded query. Keeping a single integer
/// as the task ID avoids allocating and comparing one revision value per meal
/// whenever SwiftUI reevaluates this view during calendar scrolling.
struct PlanEntryRenderRevision: Hashable, Sendable {
    let digest: Int

    @MainActor
    init(entries: [MealPlanEntry]) {
        var hasher = Hasher()
        hasher.combine(entries.count)
        for entry in entries {
            hasher.combine(entry.uuid)
            hasher.combine(entry.modifiedAt)
            hasher.combine(entry.date)
            hasher.combine(entry.mealKey)
            hasher.combine(entry.sortIndex)
            hasher.combine(entry.servingsOverride)
            hasher.combine(entry.skipped)
            hasher.combine(entry.prepReminder)
            hasher.combine(entry.plannedByName)
            hasher.combine(entry.reactionRaw)
            hasher.combine(entry.routineUUID)
            hasher.combine(entry.isEatingOut)
            hasher.combine(entry.placeName)
            if let dish = entry.dish {
                hasher.combine(dish.uuid)
                hasher.combine(dish.modifiedAt)
                hasher.combine(dish.name)
                hasher.combine(dish.glyph)
                hasher.combine(dish.needsReview)
            } else {
                hasher.combine(Optional<UUID>.none)
            }
        }
        digest = hasher.finalize()
    }
}

/// The plan's lazy, endlessly-growing list of weeks.
///
/// Kept apart from `CalendarHomeView` so that the scroll position — which is
/// written on nearly every frame the user drags — only invalidates this view.
/// Living on the calendar itself, it re-ran the week strip, the toolbar, every
/// sheet modifier and a grouping pass over the whole plan on each of those
/// writes.
@MainActor
private struct PlanScrollView: View {
    let paginator: CalendarPaginator
    let entriesByWeek: [Date: [MealPlanEntrySnapshot]]
    let mealTypes: [MealType]
    /// A day the calendar wants brought into view; cleared once handled.
    @Binding var jumpTarget: Date?
    var onDayVisibilityChange: (Bool, String) -> Void
    /// Reports the Monday-based week at the top, only when it changes.
    var onFocusWeekChange: (Date) -> Void

    @State private var anchorWeek: Date? = CalendarPaginator.normalizedWeek(of: .now)
    @State private var didSettle = false

    /// How close to either end of the loaded window the top week may come
    /// before more weeks are loaded. Growing this early is the point: the
    /// window used to be extended by a one-point spacer that only appeared
    /// once the user had already scrolled onto it, so every few weeks the plan
    /// ran into a wall and waited for a batch of sections to be built.
    private static let prefetchDistance = 3

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                #if os(iOS)
                FullPageScreenshotBridge()
                    .frame(width: 0, height: 0)
                    .accessibilityHidden(true)
                #endif

                LazyVStack(spacing: 16) {
                    ForEach(paginator.weekStarts, id: \.self) { weekStart in
                        WeekSectionView(
                            weekStart: weekStart,
                            style: .week,
                            mealTypes: mealTypes,
                            entries: entriesByWeek[weekStart] ?? [],
                            onDayVisibilityChange: onDayVisibilityChange
                        )
                        // Only a change to this week's own meals (or the
                        // household's meal types) re-runs it. Without this,
                        // every week crossing re-ran every loaded section,
                        // because the scroll callbacks are new closures.
                        .equatable()
                        .id(weekStart)
                    }
                }
                .scrollTargetLayout()
            }
            .scrollPosition(id: $anchorWeek, anchor: .top)
            .task {
                try? await Task.sleep(for: .milliseconds(350))
                await scrollToDay(.now, proxy: proxy)
                try? await Task.sleep(for: .milliseconds(250))
                didSettle = true
            }
            .onChange(of: jumpTarget) { _, target in
                guard let target else { return }
                jumpTarget = nil
                Task { await scrollToDay(target, proxy: proxy) }
            }
            .onChange(of: anchorWeek) { _, week in
                guard let week else { return }
                onFocusWeekChange(week)
                guard didSettle else { return }
                extendWindow(around: week, proxy: proxy)
            }
        }
    }

    /// Loads more weeks while the user is still a few sections away from the
    /// end of the window, so the plan never stalls at a boundary.
    private func extendWindow(around week: Date, proxy: ScrollViewProxy) {
        guard let index = paginator.weekStarts.firstIndex(of: week) else { return }

        if index >= paginator.weekStarts.count - Self.prefetchDistance {
            // Appending leaves everything already laid out where it is.
            paginator.extendFuture()
        }

        if index < Self.prefetchDistance {
            // Prepending changes every existing view's vertical position. Wait
            // for that layout update, then restore the week that was at the
            // top without an animation, so the content under the finger stays
            // put instead of snapping to a new position.
            withTransaction(Transaction(animation: nil)) {
                paginator.extendPast()
            }
            Task { @MainActor in
                await Task.yield()
                withTransaction(Transaction(animation: nil)) {
                    proxy.scrollTo(week, anchor: .top)
                }
            }
        }
    }

    /// Puts `date`'s day card at the very top of the scroll view. The week
    /// section is scrolled to first so the lazy stack materializes it — the day
    /// ids only exist once their section is built.
    private func scrollToDay(_ date: Date, proxy: ScrollViewProxy) async {
        let day = date.startOfDay
        let week = paginator.ensureLoaded(day)
        // Writing the bound scroll position is itself a scroll: it is what
        // reaches a week that was only just added to the window, which
        // `scrollTo` alone cannot do while the section has yet to be built.
        anchorWeek = week
        proxy.scrollTo(week, anchor: .top)
        try? await Task.sleep(for: .milliseconds(50))
        proxy.scrollTo(day.dayID, anchor: .top)
    }
}

/// The rapidly changing scroll visibility state is observed only here. This
/// keeps the planner's lazy stack, queries, and meal cards out of the update
/// path while the glass pill moves across the week strip.
@Observable
@MainActor
private final class PlanVisibilityTracker {
    private(set) var visibleDayIDs: Set<String> = []

    func setDayVisible(_ visible: Bool, id: String) {
        if visible {
            visibleDayIDs.insert(id)
        } else {
            visibleDayIDs.remove(id)
        }
    }
}

@MainActor
private struct TrackedWeekStrip: View {
    @Binding var weekStart: Date
    let selectedDate: Date
    let visibilityTracker: PlanVisibilityTracker
    let entries: [MealPlanEntrySnapshot]
    let mealTypes: [MealType]
    var onDropDish: ([DishReference], Date) -> Bool
    @Binding var isPickingDate: Bool
    var onJumpToDate: (Date) -> Void
    var onSelect: (Date) -> Void

    var body: some View {
        WeekStripView(
            weekStart: $weekStart,
            selectedDate: selectedDate,
            visibleDayIDs: visibilityTracker.visibleDayIDs,
            entries: entries,
            mealTypes: mealTypes,
            onDropDish: onDropDish,
            isPickingDate: $isPickingDate,
            onJumpToDate: onJumpToDate,
            onSelect: onSelect
        )
    }
}

/// A date that can drive `.sheet(item:)`.
///
/// Its identity *is* the date. It used to be a fresh `UUID()`, and the calendar
/// builds these inside a `Binding(get:)` — so every redraw produced a
/// different item, and `.sheet(item:)` dismissed the sheet it had just shown.
/// On an iPad, where the calendar stays live beside a form sheet and redraws
/// almost at once, the print, save-template and apply-template sheets
/// appeared and vanished before they could be touched.
struct IdentifiableDate: Identifiable {
    let date: Date
    var id: Date { date }
}

@MainActor
struct PDFShareSheet: View {
    let url: URL
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                Image(systemName: "doc.richtext")
                    .font(.system(size: 48))
                    .foregroundStyle(.secondary)
                Text(String(localized: "Your week is ready as a PDF."))
                ShareLink(item: url) {
                    Label(String(localized: "Share / Print"), systemImage: "square.and.arrow.up")
                }
                .buttonStyle(.borderedProminent)
            }
            .padding()
            .navigationTitle(String(localized: "Week PDF"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "Done")) { dismiss() }
                }
            }
        }
        .presentationDetents([.medium])
    }
}

@MainActor
struct UndoBanner: View {
    let offer: AppState.UndoOffer
    var dismiss: () -> Void

    var body: some View {
        HStack {
            Text(offer.message)
                .foregroundStyle(.white)
            Spacer()
            Button(String(localized: "Undo")) {
                offer.action()
                dismiss()
            }
            .foregroundStyle(.white)
            .fontWeight(.semibold)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(.black.opacity(0.85), in: Capsule())
        .task {
            try? await Task.sleep(for: .seconds(5))
            dismiss()
        }
    }
}

#Preview {
    NavigationStack { CalendarHomeView() }
        .environment(AppState.preview)
        .modelContainer(PreviewData.container)
}

#Preview("Week PDF") {
    PDFShareSheet(url: URL(fileURLWithPath: "/tmp/MealPlan-Woche.pdf"))
}

#Preview("Undo banner") {
    UndoBanner(offer: AppState.UndoOffer(message: String(localized: "Meal removed"), action: {})) {}
        .padding()
}
