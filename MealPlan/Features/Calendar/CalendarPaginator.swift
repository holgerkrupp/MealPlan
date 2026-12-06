import Foundation
import Observation

/// Keeps the endlessly-scrolling calendar's window of loaded weeks. Grows in
/// either direction as the user scrolls. All week-start dates are produced
/// through `normalizedWeek(of:)` so they compare equal as `ForEach` / scroll
/// identities.
@Observable
@MainActor
final class CalendarPaginator {
    private(set) var weekStarts: [Date]

    private let calendar = Date.mondayCalendar
    private let step = 4
    private let maxWeeks = 200

    init(reference: Date = .now, past: Int = 8, future: Int = 8) {
        let base = Self.normalizedWeek(of: reference)
        weekStarts = ((-past)...future).map { offset in
            Self.normalizedWeek(of: base.adding(weeks: offset, calendar: Date.mondayCalendar))
        }
    }

    nonisolated static func normalizedWeek(of date: Date) -> Date {
        date.startOfWeek(calendar: Date.mondayCalendar)
    }

    var firstWeek: Date { weekStarts.first ?? Self.normalizedWeek(of: .now) }
    var lastWeek: Date { weekStarts.last ?? Self.normalizedWeek(of: .now) }

    /// The half-open date range fetched for the currently materialized window.
    ///
    /// Snapped outward to fixed blocks of `queryBlockWeeks` weeks, so the
    /// query only changes when the window crosses a block boundary rather than
    /// on every four-week extension. Each change recreates the `@Query` and
    /// re-snapshots the whole window, which used to land on the scroll's
    /// critical path every few weeks (#181). Because the window is extended a
    /// few weeks before its end comes into view, the refetch at a block
    /// boundary happens while the new weeks are still off screen.
    var queryRange: DateInterval {
        Self.queryRange(firstWeek: firstWeek, lastWeek: lastWeek)
    }

    var queryWindowID: String {
        let range = queryRange
        return "\(range.start.timeIntervalSinceReferenceDate)-\(range.end.timeIntervalSinceReferenceDate)"
    }

    nonisolated static let queryBlockWeeks = 12

    /// A fixed Monday all query blocks are counted from.
    nonisolated private static let blockEpoch = normalizedWeek(of: Date(timeIntervalSinceReferenceDate: 0))

    /// The block-aligned range covering every day of the weeks from
    /// `firstWeek` through `lastWeek` (both Monday week starts).
    nonisolated static func queryRange(firstWeek: Date, lastWeek: Date) -> DateInterval {
        let calendar = Date.mondayCalendar
        let block = queryBlockWeeks
        func weekIndex(_ week: Date) -> Int {
            let days = calendar.dateComponents([.day], from: blockEpoch, to: normalizedWeek(of: week)).day ?? 0
            return Int((Double(days) / 7).rounded(.down))
        }
        func floorBlock(_ index: Int) -> Int {
            Int((Double(index) / Double(block)).rounded(.down)) * block
        }
        let startIndex = floorBlock(weekIndex(firstWeek))
        let endIndex = floorBlock(weekIndex(lastWeek)) + block
        let start = blockEpoch.adding(weeks: startIndex, calendar: calendar).startOfDay
        let end = blockEpoch.adding(weeks: endIndex, calendar: calendar).startOfDay
        return DateInterval(start: start, end: end)
    }

    func extendPast() {
        guard let first = weekStarts.first else { return }
        let newWeeks = (1...step).reversed().map {
            Self.normalizedWeek(of: first.adding(weeks: -$0, calendar: calendar))
        }
        weekStarts.insert(contentsOf: newWeeks, at: 0)
        if weekStarts.count > maxWeeks {
            weekStarts.removeLast(weekStarts.count - maxWeeks)
        }
    }

    func extendFuture() {
        guard let last = weekStarts.last else { return }
        let newWeeks = (1...step).map {
            Self.normalizedWeek(of: last.adding(weeks: $0, calendar: calendar))
        }
        weekStarts.append(contentsOf: newWeeks)
        if weekStarts.count > maxWeeks {
            weekStarts.removeFirst(weekStarts.count - maxWeeks)
        }
    }

    /// Ensure `date`'s week is loaded, extending as needed. Returns the
    /// week-start `Date` that identifies its section.
    @discardableResult
    func ensureLoaded(_ date: Date) -> Date {
        let target = Self.normalizedWeek(of: date)
        var guardCount = 0
        while target < firstWeek, guardCount < 60 { extendPast(); guardCount += 1 }
        while target > lastWeek, guardCount < 120 { extendFuture(); guardCount += 1 }
        return weekStarts.first(where: { $0 == target }) ?? target
    }
}
