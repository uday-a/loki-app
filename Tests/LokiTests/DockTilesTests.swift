import Foundation
import Testing
@testable import Loki

/// The popover's objects are read as state, so what they show must match the
/// real state: an empty day must look empty, any activity must show, and the
/// cup must be empty exactly when the Mac may sleep.
struct DockTilesTests {

    /// A day with any activity must never render as blank (level 0), and the
    /// busiest day is always the brightest, so a streak reads true at a glance.
    @Test func activity_levelsKeepEmptyDaysBlankAndScaleToBusiestDay() {
        #expect(ActivityTile.levels([0, 1, 2, 3, 4, 8]) == [0, 1, 1, 2, 2, 4])
        #expect(ActivityTile.levels([0, 1, 200]) == [0, 1, 4])           // a quiet day beside a huge one still shows
        #expect(ActivityTile.levels([0, 0, 0]) == [0, 0, 0])             // no history: nothing lit, no divide by zero
        #expect(ActivityTile.levels([5, 5]) == [4, 4])
    }

    /// History keeps only the newest 200 texts, so a busy user's older days
    /// are unknown, not empty: once History is full, only the days after the
    /// oldest kept text's day count (that day itself may have lost texts).
    @Test func activity_coveredDaysStopAtHistoryCap() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let now = cal.date(from: DateComponents(year: 2026, month: 10, day: 23, hour: 9))!
        let threeDaysAgo = cal.date(byAdding: .day, value: -3, to: now)!
        #expect(ActivityTile.coveredDays(oldest: threeDaysAgo, isFull: true, days: 42, now: now, calendar: cal) == 3)
        #expect(ActivityTile.coveredDays(oldest: threeDaysAgo, isFull: false, days: 42, now: now, calendar: cal) == 42)
        #expect(ActivityTile.coveredDays(oldest: now, isFull: true, days: 42, now: now, calendar: cal) == 0)   // 200 today: even today is partial
        #expect(ActivityTile.coveredDays(oldest: cal.date(byAdding: .day, value: -90, to: now)!,
                                         isFull: true, days: 42, now: now, calendar: cal) == 42)
        #expect(ActivityTile.coveredDays(oldest: nil, isFull: false, days: 42, now: now, calendar: cal) == 42)
    }

    /// The grid has one dot per day for whole weeks (seven to a row).
    @MainActor @Test func activity_gridIsWholeWeeks() {
        #expect(ActivityTile.days % 7 == 0)
    }

    /// The popover's Keep Awake number must never read "0" while it's holding
    /// (that looked like nothing was happening), and must switch to hours
    /// cleanly so a long session isn't "405 min".
    @Test func keepAwakeFigure_neverZeroAndRollsIntoHours() {
        #expect(KeepAwakeStatusTile.duration(0) == "1 min")
        #expect(KeepAwakeStatusTile.duration(30) == "1 min")
        #expect(KeepAwakeStatusTile.duration(41 * 60) == "41 min")
        #expect(KeepAwakeStatusTile.duration(59 * 60 + 30) == "1h 00m")
        #expect(KeepAwakeStatusTile.duration(6 * 3600 + 45 * 60) == "6h 45m")
    }
}
