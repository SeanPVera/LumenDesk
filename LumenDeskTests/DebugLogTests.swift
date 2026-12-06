import XCTest
import Combine
@testable import LumenDesk

/// Settings › Debug log: what is kept, what is dropped, how it is exported,
/// and which of LumenDesk's own events reach it.
final class DebugLogTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_700_000_000)

    private func makeLog(capacity: Int = 100, clock: TestClock? = nil) -> DebugLog {
        let clock = clock ?? TestClock(start)
        return DebugLog(capacity: capacity, now: { clock.now }, deliver: { $0() })
    }

    // MARK: - What is kept

    func testLinesKeepTheirOrderTimeAndArea() {
        let clock = TestClock(start)
        let log = makeLog(clock: clock)
        log.record(.info, .discovery, "Scan started")
        clock.now = start.addingTimeInterval(0.25)
        log.record(.error, .lifx, "Socket closed")

        let entries = log.entries
        XCTAssertEqual(entries.map(\.message), ["Scan started", "Socket closed"])
        XCTAssertEqual(entries.map(\.id), [1, 2])
        XCTAssertEqual(entries[1].date, start.addingTimeInterval(0.25))
        XCTAssertEqual(entries[1].level, .error)
        XCTAssertEqual(entries[1].category, .lifx)
    }

    func testDetailLinesAreSkippedWithoutBuildingThemUntilDetailedLoggingIsOn() {
        let log = makeLog()
        var built = 0
        func message() -> String { built += 1; return "Discovery reply" }

        log.record(.debug, .govee, message())
        XCTAssertTrue(log.entries.isEmpty)
        XCTAssertEqual(built, 0, "a discarded detail line must cost nothing")

        log.isVerbose = true
        log.record(.debug, .govee, message())
        XCTAssertEqual(log.entries.map(\.message), ["Discovery reply"])
        XCTAssertEqual(built, 1)
    }

    func testAFullLogDropsItsOldestLinesAndCountsThem() {
        for capacity in [1, 5, 10, 20, 2_000] {
            let log = makeLog(capacity: capacity)
            let total = capacity * 3 + 7
            for index in 0..<total {
                log.record(.info, .app, "line \(index)")
                XCTAssertLessThanOrEqual(log.entries.count, capacity)
            }
            let entries = log.entries
            XCTAssertEqual(entries.last?.message, "line \(total - 1)", "the newest line always survives")
            XCTAssertEqual(entries.count + log.droppedCount, total, "every line is either kept or counted as dropped")
            XCTAssertTrue(zip(entries, entries.dropFirst()).allSatisfy { $0.id + 1 == $1.id },
                          "what is kept is one unbroken run of the newest lines")
        }
    }

    func testClearingEmptiesTheLogAndTheDropCount() {
        let log = makeLog(capacity: 2)
        for index in 0..<5 { log.record(.warning, .app, "\(index)") }
        XCTAssertGreaterThan(log.droppedCount, 0)

        log.clear()

        XCTAssertTrue(log.entries.isEmpty)
        XCTAssertEqual(log.droppedCount, 0)
    }

    func testRecordingFromManyThreadsKeepsEveryLine() {
        let log = DebugLog(capacity: 5_000, deliver: { DispatchQueue.main.async(execute: $0) })
        DispatchQueue.concurrentPerform(iterations: 8) { thread in
            for index in 0..<250 { log.record(.info, .app, "thread \(thread) line \(index)") }
        }
        let ids = log.entries.map(\.id)
        XCTAssertEqual(ids.count, 2_000)
        XCTAssertEqual(Set(ids).count, 2_000)
        XCTAssertEqual(ids, ids.sorted())
    }

    func testTimestampsFollowTheOrderOfIDsAcrossThreads() {
        let clock = TickingClock(start)
        let log = DebugLog(capacity: 5_000, now: clock.next, deliver: { DispatchQueue.main.async(execute: $0) })
        DispatchQueue.concurrentPerform(iterations: 8) { thread in
            for index in 0..<250 { log.record(.info, .app, "thread \(thread) line \(index)") }
        }
        // Entries are in id order, so their times must be too.
        let dates = log.entries.map(\.date)
        XCTAssertEqual(dates.count, 2_000)
        XCTAssertEqual(dates, dates.sorted(), "a later line never carries an earlier time")
    }

    // MARK: - Change notifications

    func testABurstOfLinesNotifiesOnceUntilTheNotificationRuns() {
        var pending: [() -> Void] = []
        let log = DebugLog(capacity: 100, deliver: { pending.append($0) })
        var notifications = 0
        let subscription = log.objectWillChange.sink { _ in notifications += 1 }
        defer { subscription.cancel() }

        log.record(.info, .app, "a")
        log.record(.info, .app, "b")
        log.record(.warning, .app, "c")
        XCTAssertEqual(pending.count, 1, "three lines, one scheduled notification")

        pending.removeFirst()()
        XCTAssertEqual(notifications, 1)

        log.record(.info, .app, "d")
        XCTAssertEqual(pending.count, 1, "the next line schedules again")

        let unchanged = log.isVerbose
        log.isVerbose = unchanged
        XCTAssertEqual(pending.count, 1, "setting the same value is not a change")
    }

    // MARK: - Export

    func testExportStartsWithTheHeaderAndPutsEachEntryOnOneLine() {
        let clock = TestClock(start)
        let log = makeLog(clock: clock)
        log.record(.info, .discovery, "Scan started")
        clock.now = start.addingTimeInterval(0.25)
        log.record(.error, .lifx, "Socket closed\nerrno 9")
        clock.now = start.addingTimeInterval(60)
        let utc = TimeZone(secondsFromGMT: 0)!

        let text = log.exportText(header: ["LumenDesk 1.0 (1) on macOS"], timeZone: utc)

        XCTAssertEqual(text, """
        LumenDesk debug log
        LumenDesk 1.0 (1) on macOS
        Session started: 2023-11-14 22:13:20.000
        Exported: 2023-11-14 22:14:20.000
        Time zone: \(utc.identifier)
        Detailed logging: off
        Entries: 2

        2023-11-14 22:13:20.000  INFO   discovery Scan started
        2023-11-14 22:13:20.250  ERROR  lifx      Socket closed \u{23CE} errno 9

        """)
    }

    func testExportSaysHowManyOlderLinesWereDropped() {
        let log = makeLog(capacity: 2)
        for index in 0..<3 { log.record(.info, .app, "\(index)") }

        let text = log.exportText(timeZone: TimeZone(secondsFromGMT: 0)!)

        XCTAssertTrue(text.contains("Entries: 2 (1 older line dropped to stay under 2)"), text)
    }

    // MARK: - Filtering

    func testFiltersNarrowByLevelAreaAndText() {
        let log = makeLog()
        log.isVerbose = true
        log.record(.debug, .govee, "Discovery reply from AA at 10.0.0.2")
        log.record(.info, .discovery, "Scanning from en0 10.0.0.5/24")
        log.record(.warning, .govee, "Desk lamp [govee:AA]: setColor send failed")
        log.record(.error, .storage, "Could not save")
        let entries = log.entries

        XCTAssertEqual(DebugLogFilter().apply(to: entries).count, 4)
        XCTAssertEqual(DebugLogFilter(minimumLevel: .warning).apply(to: entries).map(\.message),
                       ["Desk lamp [govee:AA]: setColor send failed", "Could not save"])
        XCTAssertEqual(DebugLogFilter(category: .govee).apply(to: entries).count, 2)
        XCTAssertEqual(DebugLogFilter(searchText: "  DESK lamp ").apply(to: entries).count, 1,
                       "search ignores case and surrounding spaces")
        XCTAssertEqual(DebugLogFilter(searchText: "storage").apply(to: entries).count, 1,
                       "search also matches the area's name")
        XCTAssertEqual(DebugLogFilter(minimumLevel: .info, category: .govee).apply(to: entries).count, 1)
    }

    // MARK: - What LumenDesk records

    @MainActor
    func testAlertsAndActivityReachTheLog() {
        let log = makeLog()
        let manager = makeManager(log: log)

        manager.publishError("Desk lamp did not confirm the change.")
        manager.logActivity(.scan, title: "Scan found no lights", detail: "No responses found", isFailure: true)
        manager.logActivity(.system, title: "Configuration exported")

        let recent = Array(log.entries.suffix(3))
        XCTAssertEqual(recent.map(\.level), [.error, .warning, .info])
        XCTAssertEqual(recent.map(\.category), [.app, .discovery, .app])
        XCTAssertEqual(recent.map(\.message), [
            "Desk lamp did not confirm the change.",
            "Scan found no lights: No responses found",
            "Configuration exported",
        ])
    }

    @MainActor
    func testLinesWrittenInTheSampleRoomSaySo() {
        let log = makeLog()
        let manager = makeManager(log: log)

        manager.enterDemoMode()
        manager.publishError("Demo failure: Desk lamp intentionally did not respond.")
        manager.exitDemoMode()

        let messages = log.entries.map(\.message)
        XCTAssertTrue(messages.contains("Sample Room opened; commands now go to simulated lights only"), "\(messages)")
        XCTAssertTrue(messages.contains("Sample Room \u{00B7} Demo failure: Desk lamp intentionally did not respond."), "\(messages)")
        XCTAssertTrue(messages.contains("Sample Room closed; back to live lights"), "\(messages)")
    }

    @MainActor
    func testAFailedSaveIsLoggedInsteadOfVanishing() {
        let log = makeLog()
        let manager = LightManager(defaults: isolatedDefaults(), persistenceStore: FailingPersistence(),
                                   debugLog: log)

        manager.persistApplicationState()

        let failure = log.entries.last
        XCTAssertEqual(failure?.level, .error)
        XCTAssertEqual(failure?.category, .storage)
        XCTAssertEqual(failure?.message, "Could not save rooms, Looks and settings: The disk is full.")
    }

    @MainActor
    func testARepeatedSaveFailureIsLoggedOnceUntilItChangesOrRecovers() {
        let log = makeLog()
        let persistence = FailingPersistence()
        persistence.failure = nil
        let manager = LightManager(defaults: isolatedDefaults(), persistenceStore: persistence, debugLog: log)
        log.clear()

        persistence.failure = DiskFull()
        manager.persistApplicationState()
        manager.persistApplicationState()
        manager.persistApplicationState()
        XCTAssertEqual(log.entries.filter { $0.category == .storage }.map(\.message),
                       ["Could not save rooms, Looks and settings: The disk is full."],
                       "a disk that stays full is one line, not one per edit")

        persistence.failure = ReadOnlyVolume()
        manager.persistApplicationState()
        persistence.failure = nil
        manager.persistApplicationState()
        manager.persistApplicationState()

        let storage = log.entries.filter { $0.category == .storage }
        XCTAssertEqual(storage.map(\.message), [
            "Could not save rooms, Looks and settings: The disk is full.",
            "The previous save failure repeated 2 more times",
            "Could not save rooms, Looks and settings: The volume is read-only.",
            "Saving works again after 4 failed attempts",
        ])
        XCTAssertEqual(storage.map(\.level), [.error, .error, .error, .info])
        XCTAssertNil(manager.persistenceFailureStreak)
    }

    @MainActor
    func testDiscoveryProbesAreSummarisedPerVendor() {
        let log = makeLog()
        let manager = makeManager(log: log)
        var healthy = DiscoveryProbeReport(interfaces: ["en0 192.168.1.42/24"])
        healthy.datagramsSent = 260
        healthy.addressesUnoccupied = 245
        var refused = DiscoveryProbeReport(interfaces: ["utun3 10.8.0.2/24"])
        refused.datagramsFailed = 12
        refused.lastError = "Network is unreachable"

        manager.logProbeReport(healthy, from: .lifx, running: true)
        manager.logProbeReport(refused, from: .govee, running: true)
        manager.logProbeReport(nil, from: .lifx, running: true)
        manager.logProbeReport(nil, from: .govee, running: false)

        let entries = log.entries
        XCTAssertEqual(entries.map(\.level), [.info, .warning, .warning],
                       "a client that never started has already said why")
        XCTAssertEqual(entries.map(\.category), [.lifx, .govee, .lifx])
        XCTAssertEqual(entries[0].message, "LIFX discovery: \(healthy.summary)")
        XCTAssertEqual(entries[2].message, "LIFX discovery reported no probes for this scan")
    }

    func testDetailedLoggingStartsFromTheSavedPreference() {
        let defaults = isolatedDefaults()
        defaults.set(true, forKey: DebugLog.verbosePreferenceKey)

        XCTAssertTrue(DebugLog(preferences: defaults).isVerbose)
        XCTAssertFalse(DebugLog(preferences: isolatedDefaults()).isVerbose)
        XCTAssertFalse(DebugLog().isVerbose)
    }

    @MainActor
    func testALightManagerLeavesTheLogsVerbosityAlone() {
        let defaults = isolatedDefaults()
        defaults.set(true, forKey: DebugLog.verbosePreferenceKey)
        let log = makeLog()

        _ = LightManager(defaults: defaults, persistenceStore: temporaryPersistenceStore(), debugLog: log)

        XCTAssertFalse(log.isVerbose, "a manager's defaults must not flip a log it was handed, the shared one included")
    }

    @MainActor
    func testADiscoveryReplyIsADetailLineAndANewLightIsNoted() async {
        let log = makeLog()
        let manager = makeManager(log: log)
        // Detail lines are kept only when asked for.
        log.isVerbose = true

        manager.lifxDiscovered(macHex: "AABBCCDDEEFF", address: "192.168.1.25")
        await waitUntil { manager.devices.count == 1 }

        let entries = log.entries
        let reply = entries.first { $0.message == "Discovery reply from AABBCCDDEEFF at 192.168.1.25" }
        XCTAssertEqual(reply?.level, .debug)
        XCTAssertEqual(reply?.category, .lifx)
        let added = entries.first { $0.message.contains("[lifx:AABBCCDDEEFF] new:") }
        XCTAssertEqual(added?.level, .info)
        XCTAssertEqual(added?.category, .discovery)
    }

    // MARK: - Helpers

    /// The log starts empty, so assertions see only what the test did.
    @MainActor
    private func makeManager(log: DebugLog) -> LightManager {
        let manager = LightManager(defaults: isolatedDefaults(), persistenceStore: temporaryPersistenceStore(),
                                   debugLog: log)
        log.clear()
        return manager
    }

    private func isolatedDefaults() -> UserDefaults {
        UserDefaults(suiteName: "LumenDeskTests.DebugLog.\(UUID().uuidString)")!
    }

    @MainActor
    private func waitUntil(_ condition: @escaping @MainActor () -> Bool, attempts: Int = 200) async {
        for _ in 0..<attempts {
            if condition() { return }
            try? await Task.sleep(nanoseconds: 1_000_000)
        }
        XCTFail("Timed out waiting for asynchronous state change")
    }
}

/// Each reading is a millisecond after the last, from any thread.
private final class TickingClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date
    init(_ start: Date) { current = start }

    func next() -> Date {
        lock.lock(); defer { lock.unlock() }
        current = current.addingTimeInterval(0.001)
        return current
    }
}

private final class TestClock {
    var now: Date
    init(_ now: Date) { self.now = now }
}

private struct DiskFull: LocalizedError {
    var errorDescription: String? { "The disk is full." }
}

private struct ReadOnlyVolume: LocalizedError {
    var errorDescription: String? { "The volume is read-only." }
}

private final class FailingPersistence: ApplicationPersistence {
    /// Thrown by every save; nil lets saves succeed.
    var failure: Error? = DiskFull()

    func load() -> PersistedApplicationState { PersistedApplicationState() }
    func save(_ state: PersistedApplicationState) throws {
        if let failure { throw failure }
    }
    func exportConfiguration(from state: PersistedApplicationState) throws -> Data { try JSONEncoder().encode(state) }
    func importingConfiguration(from data: Data, into currentState: PersistedApplicationState) throws -> PersistedApplicationState {
        try JSONDecoder().decode(PersistedApplicationState.self, from: data)
    }
}
