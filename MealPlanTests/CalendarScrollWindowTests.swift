import Testing
import Foundation
import Synchronization
@testable import MealPlan

/// #181: crossing the paginator's extension threshold must not refetch and
/// re-render the whole loaded window every few weeks.
@MainActor
struct CalendarScrollWindowTests {

    private let reference = DeepLink.parseDate("2026-12-28")!

    @Test func queryWindowSurvivesMostExtensionsAndAlwaysCoversTheLoadedWeeks() {
        let paginator = CalendarPaginator(reference: reference)
        var changes = 0
        var lastID = paginator.queryWindowID

        for _ in 0..<15 {
            paginator.extendFuture()
            if paginator.queryWindowID != lastID { changes += 1; lastID = paginator.queryWindowID }
            #expect(paginator.queryRange.start <= paginator.firstWeek)
            #expect(paginator.queryRange.end >= paginator.lastWeek.adding(days: 7, calendar: Date.mondayCalendar))
        }
        // 60 new weeks in 12-week blocks: about five refetches, not fifteen.
        #expect(changes <= 6)

        for _ in 0..<15 {
            paginator.extendPast()
            #expect(paginator.queryRange.start <= paginator.firstWeek)
            #expect(paginator.queryRange.end >= paginator.lastWeek.adding(days: 7, calendar: Date.mondayCalendar))
        }
    }

    @Test func queryWindowStartsAndEndsOnMondaysAcrossTheYearBoundary() {
        let week = CalendarPaginator.normalizedWeek(of: reference)
        let range = CalendarPaginator.queryRange(firstWeek: week, lastWeek: week)
        #expect(range.start == CalendarPaginator.normalizedWeek(of: range.start))
        #expect(range.end == CalendarPaginator.normalizedWeek(of: range.end))
        #expect(range.start <= week)
        #expect(range.end >= week.adding(days: 7, calendar: Date.mondayCalendar))
        let weeks = Date.mondayCalendar.dateComponents([.day], from: range.start, to: range.end).day! / 7
        #expect(weeks == CalendarPaginator.queryBlockWeeks)
    }

    @Test func snapshotStoreGroupsByWeekAndIgnoresUnchangedRefetches() {
        let monday = CalendarPaginator.normalizedWeek(of: reference)
        let a = MealPlanEntrySnapshot(MealPlanEntry(date: monday, mealKey: "lunch"))
        let b = MealPlanEntrySnapshot(MealPlanEntry(date: monday.adding(days: 8), mealKey: "dinner"))
        let store = CalendarEntrySnapshotStore()

        store.update(with: [a, b])
        #expect(store.entriesByWeek[monday] == [a])
        #expect(store.entriesByWeek[monday.adding(days: 7)] == [b])

        let writes = Mutex(0)
        withObservationTracking { _ = store.entriesByWeek } onChange: { writes.withLock { $0 += 1 } }
        store.update(with: [a, b])
        #expect(writes.withLock { $0 } == 0)
    }

    @Test func stripWeekStartingOnSundaySpansTwoMondayWeeks() {
        let monday = CalendarPaginator.normalizedWeek(of: reference)
        let sunday = monday.adding(days: -1)
        let onSunday = MealPlanEntrySnapshot(MealPlanEntry(date: sunday, mealKey: "lunch"))
        let onSaturday = MealPlanEntrySnapshot(MealPlanEntry(date: monday.adding(days: 5), mealKey: "lunch"))
        let nextSunday = MealPlanEntrySnapshot(MealPlanEntry(date: monday.adding(days: 6), mealKey: "lunch"))
        let store = CalendarEntrySnapshotStore()
        store.update(with: [onSunday, onSaturday, nextSunday])

        let strip = store.entries(forStripWeek: sunday).map(\.uuid)
        #expect(Set(strip) == Set([onSunday.uuid, onSaturday.uuid, nextSunday.uuid]))
    }
}
