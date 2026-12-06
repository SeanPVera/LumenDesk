import Foundation
#if canImport(Combine)
import Combine
#endif
#if canImport(os)
import os
#endif

/// One line of the debug log.
struct DebugLogEntry: Identifiable, Equatable {
    enum Level: Int, CaseIterable, Comparable, Identifiable {
        /// Routine traffic, recorded only while detailed logging is on.
        case debug
        case info
        case warning
        case error

        var id: Int { rawValue }

        static func < (lhs: Level, rhs: Level) -> Bool { lhs.rawValue < rhs.rawValue }

        var title: String {
            switch self {
            case .debug: return "Detail"
            case .info: return "Info"
            case .warning: return "Warning"
            case .error: return "Error"
            }
        }

        /// Fixed width, so exported lines stay in columns.
        var tag: String {
            switch self {
            case .debug: return "DETAIL"
            case .info: return "INFO  "
            case .warning: return "WARN  "
            case .error: return "ERROR "
            }
        }
    }

    enum Category: String, CaseIterable, Identifiable {
        case app, discovery, lifx, govee, nanoleaf, command, scene, schedule, storage

        var id: String { rawValue }

        var title: String {
            switch self {
            case .app: return "App"
            case .discovery: return "Discovery"
            case .lifx: return "LIFX"
            case .govee: return "Govee"
            case .nanoleaf: return "Nanoleaf"
            case .command: return "Commands"
            case .scene: return "Looks & scenes"
            case .schedule: return "Schedules"
            case .storage: return "Storage"
            }
        }
    }

    let id: UInt64
    let date: Date
    let level: Level
    let category: Category
    let message: String
}

/// Which entries the Settings log shows. Pure, so the filtering is tested
/// without a view.
struct DebugLogFilter: Equatable {
    var minimumLevel: DebugLogEntry.Level = .debug
    /// `nil` shows every category.
    var category: DebugLogEntry.Category? = nil
    var searchText: String = ""

    func includes(_ entry: DebugLogEntry) -> Bool {
        guard entry.level >= minimumLevel else { return false }
        if let category, entry.category != category { return false }
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return true }
        return entry.message.localizedCaseInsensitiveContains(query)
            || entry.category.title.localizedCaseInsensitiveContains(query)
    }

    func apply(to entries: [DebugLogEntry]) -> [DebugLogEntry] {
        entries.filter(includes)
    }
}

/// A capped, in-memory record of what LumenDesk did and what went wrong this
/// session, for the Debug log page in Settings.
///
/// It is written from the main actor and from the transport clients' socket
/// queues alike, so the buffer sits behind a lock and `record` may be called
/// from any thread. Views observe it directly rather than through
/// `LightManager`: a burst of lines re-renders the log page, not every view
/// that watches the app state. Change notifications are coalesced to one per
/// pass of the main queue.
///
/// Nothing is written to disk. The `shared` instance also mirrors each line
/// to the unified system log with the default (private) redaction, so names
/// and addresses read in full only under a debugger.
final class DebugLog: ObservableObject, @unchecked Sendable {
    /// The app's log. It reads the Settings switch from the standard
    /// defaults, the store that switch's `@AppStorage` writes, so no other
    /// owner (a `LightManager` with test defaults, say) sets its verbosity.
    static let shared = DebugLog(mirrorsToSystemLog: true, preferences: .standard)
    static let defaultCapacity = 2_000
    /// `UserDefaults` key for the "detailed logging" switch in Settings.
    static let verbosePreferenceKey = "LumenDesk.debugLog.verbose.v1"

    let capacity: Int
    let sessionStart: Date

    private let now: () -> Date
    private let deliver: (@escaping () -> Void) -> Void
    private let mirrorsToSystemLog: Bool
    private let lock = NSLock()
    private var storage: [DebugLogEntry] = []
    private var nextID: UInt64 = 1
    private var verbose = false
    private var dropped = 0
    private var notificationPending = false

    /// - Parameters:
    ///   - preferences: where to read the saved "detailed logging" switch;
    ///     `nil` starts with it off.
    ///   - deliver: runs change notifications; the main queue by default,
    ///     because SwiftUI must hear `objectWillChange` there. Tests pass a
    ///     synchronous closure.
    init(capacity: Int = DebugLog.defaultCapacity,
         mirrorsToSystemLog: Bool = false,
         preferences: UserDefaults? = nil,
         now: @escaping () -> Date = Date.init,
         deliver: @escaping (@escaping () -> Void) -> Void = { DispatchQueue.main.async(execute: $0) }) {
        self.capacity = max(1, capacity)
        self.mirrorsToSystemLog = mirrorsToSystemLog
        self.now = now
        self.deliver = deliver
        self.sessionStart = now()
        self.verbose = preferences?.bool(forKey: DebugLog.verbosePreferenceKey) ?? false
    }

    /// Whether `.debug` lines are kept. Off by default: they cover routine
    /// traffic such as every discovery reply.
    var isVerbose: Bool {
        get { lock.lock(); defer { lock.unlock() }; return verbose }
        set {
            lock.lock()
            let changed = verbose != newValue
            verbose = newValue
            let notify = changed && claimNotification()
            lock.unlock()
            if notify { scheduleNotification() }
        }
    }

    /// Oldest first.
    var entries: [DebugLogEntry] {
        lock.lock(); defer { lock.unlock() }
        return storage
    }

    /// Lines discarded to stay within `capacity` since the last `clear()`.
    var droppedCount: Int {
        lock.lock(); defer { lock.unlock() }
        return dropped
    }

    /// Safe from any thread. The message is not built when the line would be
    /// discarded, so detailed lines cost nothing while detailed logging is off.
    func record(_ level: DebugLogEntry.Level, _ category: DebugLogEntry.Category,
                _ message: @autoclosure () -> String) {
        if level == .debug && !isVerbose { return }
        // Built outside the lock: the message may read state that logs.
        let text = message()
        lock.lock()
        // The time is read under the lock with the id, so ids and timestamps
        // can never disagree about which of two threads came first.
        let entry = DebugLogEntry(id: nextID, date: now(), level: level, category: category, message: text)
        nextID += 1
        if storage.count >= capacity {
            // Trim in chunks so a full log is not shifted on every line.
            let excess = storage.count - capacity + 1
            let removal = min(storage.count, max(excess, capacity / 10))
            storage.removeFirst(removal)
            dropped += removal
        }
        storage.append(entry)
        let notify = claimNotification()
        lock.unlock()
        mirror(entry)
        if notify { scheduleNotification() }
    }

    func clear() {
        lock.lock()
        storage.removeAll()
        dropped = 0
        let notify = claimNotification()
        lock.unlock()
        if notify { scheduleNotification() }
    }

    /// Plain text for Copy and Export: the caller's header lines, then every
    /// entry oldest first, one per line.
    func exportText(header: [String] = [], timeZone: TimeZone = .current) -> String {
        lock.lock()
        let snapshot = storage
        let droppedLines = dropped
        let detailed = verbose
        lock.unlock()

        let stamp = DebugLog.timestampFormatter(timeZone: timeZone)
        var lines = ["LumenDesk debug log"]
        lines.append(contentsOf: header)
        lines.append("Session started: \(stamp.string(from: sessionStart))")
        lines.append("Exported: \(stamp.string(from: now()))")
        lines.append("Time zone: \(timeZone.identifier)")
        lines.append("Detailed logging: \(detailed ? "on" : "off")")
        var count = "Entries: \(snapshot.count)"
        if droppedLines > 0 {
            count += " (\(droppedLines) older line\(droppedLines == 1 ? "" : "s") dropped to stay under \(capacity))"
        }
        lines.append(count)
        lines.append("")
        for entry in snapshot {
            lines.append(DebugLog.line(for: entry, formatter: stamp))
        }
        return lines.joined(separator: "\n") + "\n"
    }

    static func line(for entry: DebugLogEntry, formatter: DateFormatter) -> String {
        let area = entry.category.rawValue.padding(toLength: 9, withPad: " ", startingAt: 0)
        // One entry, one line: a message that carries a newline (an error
        // description, say) must not start a line that looks like an entry.
        let message = entry.message
            .replacingOccurrences(of: "\r\n", with: " \u{23CE} ")
            .replacingOccurrences(of: "\n", with: " \u{23CE} ")
            .replacingOccurrences(of: "\r", with: " \u{23CE} ")
        return "\(formatter.string(from: entry.date))  \(entry.level.tag) \(area) \(message)"
    }

    static func timestampFormatter(timeZone: TimeZone) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        return formatter
    }

    // MARK: Private

    /// Call with the lock held. True when this caller must schedule the
    /// notification; later callers ride on the one already pending.
    private func claimNotification() -> Bool {
        guard !notificationPending else { return false }
        notificationPending = true
        return true
    }

    /// Call without the lock: a synchronous `deliver` re-enters it.
    private func scheduleNotification() {
        deliver { [weak self] in
            guard let self else { return }
            self.lock.lock()
            self.notificationPending = false
            self.lock.unlock()
            #if canImport(Combine)
            self.objectWillChange.send()
            #endif
        }
    }

    #if canImport(os)
    /// One per area, made once: `record` runs on socket queues as well.
    private static let systemLoggers: [DebugLogEntry.Category: Logger] = {
        let subsystem = Bundle.main.bundleIdentifier ?? "LumenDesk"
        return Dictionary(uniqueKeysWithValues: DebugLogEntry.Category.allCases.map {
            ($0, Logger(subsystem: subsystem, category: $0.rawValue))
        })
    }()
    #endif

    private func mirror(_ entry: DebugLogEntry) {
        #if canImport(os)
        guard mirrorsToSystemLog, let logger = DebugLog.systemLoggers[entry.category] else { return }
        switch entry.level {
        case .debug: logger.debug("\(entry.message)")
        case .info: logger.info("\(entry.message)")
        case .warning: logger.warning("\(entry.message)")
        case .error: logger.error("\(entry.message)")
        }
        #endif
    }
}
