import Foundation

enum DeviceCommandPhase: String, Codable {
    case idle, queued, sending, applied, failed

    var title: String {
        switch self {
        case .idle: return "Idle"
        case .queued: return "Queued"
        case .sending: return "Sending"
        case .applied: return "Applied"
        case .failed: return "Failed"
        }
    }

    var symbol: String {
        switch self {
        case .idle: return "circle"
        case .queued: return "clock"
        case .sending: return "arrow.up.circle"
        case .applied: return "checkmark.circle.fill"
        case .failed: return "exclamationmark.triangle.fill"
        }
    }
}

enum CommandLifecyclePhase: Equatable {
    /// Nothing has been sent and the light has not reported anything yet.
    /// Not knowing is its own state: it must never read as confirmed.
    case unobserved
    case queued
    case sending
    case applied
    case confirmed
    case failed
    case timedOut
    case cancelled
    case sent

    var displayPhase: DeviceCommandPhase {
        switch self {
        case .queued: return .queued
        case .sending: return .sending
        case .applied: return .applied
        case .unobserved, .confirmed, .cancelled, .sent: return .idle
        case .failed, .timedOut: return .failed
        }
    }
}

struct DeviceCommandState: Equatable {
    var lifecycle: CommandLifecyclePhase
    var summary: String
    var updatedAt: Date
    var retryCount: Int

    var phase: DeviceCommandPhase { lifecycle.displayPhase }

    init(
        lifecycle: CommandLifecyclePhase = .unobserved,
        summary: String = "No reading yet",
        updatedAt: Date = Date(),
        retryCount: Int = 0
    ) {
        self.lifecycle = lifecycle
        self.summary = summary
        self.updatedAt = updatedAt
        self.retryCount = retryCount
    }
}

struct ConfirmedDeviceState: Equatable {
    var isOn: Bool
    var brightness: Double
    var colorHex: String
    var kelvin: Int
    var nanoleafAppearance: NanoleafAppearance? = nil
    var confirmedAt: Date
}

struct ExpectedDeviceState: Equatable {
    struct Color: Equatable {
        var red: Double
        var green: Double
        var blue: Double
    }

    var isOn: Bool?
    var brightness: Double?
    var color: Color?
    var kelvin: Int?
    var nanoleafAppearance: NanoleafAppearance?
}

struct ReportedDeviceState {
    var isOn: Bool
    var brightness: Double
    var red: Double
    var green: Double
    var blue: Double
    var kelvin: Int
    var nanoleafAppearance: NanoleafAppearance? = nil
}

extension ExpectedDeviceState {
    /// Whether a reading shows everything this request asked for. The
    /// tolerances cover each vendor's rounding, not a different setting.
    func matches(_ reported: ReportedDeviceState) -> Bool {
        if let appearance = nanoleafAppearance, appearance != reported.nanoleafAppearance { return false }
        if let value = isOn, value != reported.isOn { return false }
        if let value = brightness, abs(value - reported.brightness) > 0.03 { return false }
        if let value = kelvin, abs(value - reported.kelvin) > 100 { return false }
        if let value = color {
            let distance = max(
                abs(value.red - reported.red),
                max(abs(value.green - reported.green), abs(value.blue - reported.blue))
            )
            if distance > 0.06 { return false }
        }
        return true
    }
}

extension ReportedDeviceState {
    init(_ confirmed: ConfirmedDeviceState) {
        let rgb = ExternalChange.rgbValue(hex: confirmed.colorHex) ?? 0xFFFFFF
        self.init(isOn: confirmed.isOn, brightness: confirmed.brightness,
                  red: Double((rgb >> 16) & 0xFF) / 255,
                  green: Double((rgb >> 8) & 0xFF) / 255,
                  blue: Double(rgb & 0xFF) / 255,
                  kelvin: confirmed.kelvin, nanoleafAppearance: confirmed.nanoleafAppearance)
    }
}

/// Owns the vendor-neutral lifecycle of lighting commands. Vendor clients
/// still encode packets and perform transport; this coordinator tracks the
/// command from queueing through confirmation, failure, timeout, or cancel.
@MainActor
final class CommandCoordinator {
    struct State: Equatable {
        var pendingDeviceIDs: Set<String> = []
        var commandStates: [String: DeviceCommandState] = [:]
        var confirmedStates: [String: ConfirmedDeviceState] = [:]
        var expectedStates: [String: ExpectedDeviceState] = [:]
        var recoveringDeviceIDs: Set<String> = []
        /// What a failed or timed-out command asked for. Kept until the light
        /// shows it or something newer is asked, so a light that merely
        /// answers again is not mistaken for one that took the change.
        var failedExpectations: [String: ExpectedDeviceState] = [:]
        /// Lights whose last layout (segments, zones) was sent but which
        /// report nothing about it. Confirming their power or brightness does
        /// not confirm the layout.
        var unreadableLayoutIDs: Set<String> = []
    }

    /// Enough of a sent command to send it again.
    private struct IssuedCommand {
        let key: String
        let summary: String
        let debounceNanoseconds: UInt64?
        let simulated: SimulatedCommand?
        let send: @MainActor () -> Void
        let refresh: @MainActor () -> Void
        let timedOut: @MainActor () -> Void
    }

    struct Timing {
        var defaultDebounceNanoseconds: UInt64 = 80_000_000
        var confirmationRefreshNanoseconds: UInt64 = 1_200_000_000
        var commandTimeoutNanoseconds: UInt64 = 3_500_000_000
        var appliedDisplayNanoseconds: UInt64 = 1_200_000_000
        var simulatedResultNanoseconds: UInt64 = 450_000_000
        var unconfirmedAppliedNanoseconds: UInt64 = 900_000_000

        static let production = Timing()
    }

    struct SimulatedCommand {
        let isStale: @MainActor () -> Bool
        let didFail: @MainActor () -> Void
    }

    typealias Sleep = @Sendable (UInt64) async throws -> Void

    var onChange: (() -> Void)?

    private(set) var state: State
    private let timing: Timing
    private let now: () -> Date
    private let sleep: Sleep
    private var commandTasks: [String: Task<Void, Never>] = [:]
    private var commandTaskTokens: [String: UUID] = [:]
    private var commandTimeoutTasks: [String: Task<Void, Never>] = [:]
    private var confirmationRefreshTasks: [String: Task<Void, Never>] = [:]
    private var settlingTasks: [String: Task<Void, Never>] = [:]
    /// The commands behind each light's current request, in send order.
    private var issuedCommands: [String: [IssuedCommand]] = [:]

    init(
        state: State = State(),
        timing: Timing = .production,
        now: @escaping () -> Date = Date.init,
        sleep: @escaping Sleep = { try await Task.sleep(nanoseconds: $0) }
    ) {
        self.state = state
        self.timing = timing
        self.now = now
        self.sleep = sleep
    }

    var pendingDeviceIDs: Set<String> { state.pendingDeviceIDs }
    var commandStates: [String: DeviceCommandState] { state.commandStates }
    var confirmedStates: [String: ConfirmedDeviceState] { state.confirmedStates }

    func commandState(for deviceID: String) -> DeviceCommandState {
        state.commandStates[deviceID] ?? DeviceCommandState()
    }

    func markQueued(_ deviceID: String, summary: String = "Applying change") {
        updateState {
            state.recoveringDeviceIDs.remove(deviceID)
            state.failedExpectations.removeValue(forKey: deviceID)
            state.pendingDeviceIDs.insert(deviceID)
            state.commandStates[deviceID] = DeviceCommandState(
                lifecycle: .queued,
                summary: summary,
                updatedAt: now()
            )
        }
    }

    func expectPower(deviceID: String, isOn: Bool) {
        updateState {
            state.expectedStates[deviceID, default: ExpectedDeviceState()].isOn = isOn
        }
    }

    func expectBrightness(deviceID: String, brightness: Double) {
        updateState {
            state.expectedStates[deviceID, default: ExpectedDeviceState()].brightness = max(0, min(1, brightness))
        }
    }

    func expectColor(deviceID: String, red: Double, green: Double, blue: Double) {
        updateState {
            state.expectedStates[deviceID, default: ExpectedDeviceState()].color = .init(
                red: red,
                green: green,
                blue: blue
            )
            state.expectedStates[deviceID]?.kelvin = nil
        }
    }

    func expectKelvin(deviceID: String, kelvin: Int) {
        updateState {
            state.expectedStates[deviceID, default: ExpectedDeviceState()].kelvin = kelvin
            state.expectedStates[deviceID]?.color = nil
        }
    }

    func expectNanoleafAppearance(deviceID: String, appearance: NanoleafAppearance) {
        updateState {
            state.expectedStates[deviceID, default: ExpectedDeviceState()].nanoleafAppearance = appearance
            if appearance.colorMode == "effect" {
                state.expectedStates[deviceID]?.color = nil
                state.expectedStates[deviceID]?.kelvin = nil
            }
        }
    }

    func reportedStateMatchesExpectation(deviceID: String, reported: ReportedDeviceState) -> Bool {
        // A recovery asks for a reading rather than a particular desired state.
        // Discovery alone does not call this method, so it cannot confirm one.
        if state.recoveringDeviceIDs.contains(deviceID) { return true }
        // A reply that arrives while a command is still waiting to be sent was
        // not caused by it, whatever it happens to say.
        guard !hasUnsentCommand(deviceID), let expected = state.expectedStates[deviceID] else { return false }
        return expected.matches(reported)
    }

    private func hasUnsentCommand(_ deviceID: String) -> Bool {
        commandTasks.keys.contains { $0.hasPrefix("\(deviceID)|") }
    }

    /// Whether this light has a failed change that can be sent again.
    func canRetryFailedChange(deviceID: String) -> Bool {
        state.commandStates[deviceID]?.phase == .failed && issuedCommands[deviceID]?.isEmpty == false
    }

    /// Sends a failed change again, exactly as it was asked for. Only lights
    /// whose last change failed are touched. Returns false when there is
    /// nothing to send.
    @discardableResult
    func retryFailedChange(deviceID: String) -> Bool {
        guard canRetryFailedChange(deviceID: deviceID), let commands = issuedCommands[deviceID] else { return false }
        let expected = state.failedExpectations[deviceID]
        let attempts = state.commandStates[deviceID]?.retryCount ?? 0
        for command in commands {
            enqueue(deviceID: deviceID, coalescingKey: command.key, summary: command.summary,
                    debounceNanoseconds: command.debounceNanoseconds, simulated: command.simulated,
                    send: command.send, refresh: command.refresh, timedOut: command.timedOut)
        }
        updateState {
            state.expectedStates[deviceID] = expected
            state.commandStates[deviceID]?.retryCount = attempts + 1
        }
        return true
    }

    func enqueue(
        deviceID: String,
        coalescingKey: String,
        summary: String,
        debounceNanoseconds: UInt64? = nil,
        simulated: SimulatedCommand? = nil,
        send: @escaping @MainActor () -> Void,
        refresh: @escaping @MainActor () -> Void,
        timedOut: @escaping @MainActor () -> Void
    ) {
        settlingTasks[deviceID]?.cancel()
        settlingTasks[deviceID] = nil
        if state.commandStates[deviceID]?.phase == .failed {
            // A new request replaces the failed one rather than joining it.
            issuedCommands[deviceID] = nil
        }
        issuedCommands[deviceID, default: []].removeAll { $0.key == coalescingKey }
        issuedCommands[deviceID, default: []].append(IssuedCommand(
            key: coalescingKey, summary: summary, debounceNanoseconds: debounceNanoseconds,
            simulated: simulated, send: send, refresh: refresh, timedOut: timedOut
        ))
        markQueued(deviceID, summary: summary)
        if Self.replacesLayout(coalescingKey) { updateState { state.unreadableLayoutIDs.remove(deviceID) } }
        let taskKey = "\(deviceID)|\(coalescingKey)"
        commandTasks[taskKey]?.cancel()
        let taskToken = UUID()
        commandTaskTokens[taskKey] = taskToken

        if let simulated {
            commandTasks[taskKey] = Task { @MainActor [weak self] in
                guard let self else { return }
                defer { self.finishCommandTask(taskKey, token: taskToken) }
                guard await self.awaitDelay(self.timing.simulatedResultNanoseconds) else { return }
                let failed = simulated.isStale()
                self.updateState {
                    self.state.pendingDeviceIDs.remove(deviceID)
                    if failed { self.state.failedExpectations[deviceID] = self.state.expectedStates[deviceID] }
                    self.state.expectedStates.removeValue(forKey: deviceID)
                    self.state.commandStates[deviceID] = DeviceCommandState(
                        lifecycle: failed ? .failed : .applied,
                        summary: failed ? "Simulated timeout" : "Simulated: \(summary)",
                        updatedAt: self.now(),
                        retryCount: self.state.commandStates[deviceID]?.retryCount ?? 0
                    )
                }
                if !failed { self.issuedCommands[deviceID] = nil }
                if failed {
                    simulated.didFail()
                } else {
                    self.settlingTasks[deviceID] = Task { @MainActor [weak self] in
                        guard let self,
                              await self.awaitDelay(self.timing.appliedDisplayNanoseconds),
                              self.state.commandStates[deviceID]?.phase == .applied else { return }
                        self.updateState {
                            self.state.commandStates[deviceID] = DeviceCommandState(
                                lifecycle: self.settledLifecycle(deviceID),
                                summary: "Simulated: \(summary)",
                                updatedAt: self.now(),
                                retryCount: self.state.commandStates[deviceID]?.retryCount ?? 0
                            )
                        }
                    }
                }
            }
            return
        }

        let delay = debounceNanoseconds ?? timing.defaultDebounceNanoseconds
        commandTasks[taskKey] = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.finishCommandTask(taskKey, token: taskToken) }
            guard await self.awaitDelay(delay) else { return }
            self.updateState {
                self.state.commandStates[deviceID] = DeviceCommandState(
                    lifecycle: .sending,
                    summary: summary,
                    updatedAt: self.now(),
                    retryCount: self.state.commandStates[deviceID]?.retryCount ?? 0
                )
            }
            send()
            self.startTimeout(deviceID: deviceID, summary: summary, timedOut: timedOut)
            self.scheduleConfirmationRefresh(deviceID: deviceID, refresh: refresh)
        }
    }

    /// Folds in a reply from the light. `carriesState` is false for replies
    /// that only prove it is reachable (discovery, zone readings): those say
    /// nothing about power, level or colour, so they neither confirm a
    /// command nor become the last reported state.
    func recordObservation(
        deviceID: String,
        confirmedState: ConfirmedDeviceState,
        confirmsPendingCommand: Bool,
        carriesState: Bool = true
    ) {
        guard carriesState else { return }
        let wasRecovering = state.recoveringDeviceIDs.contains(deviceID)
        if confirmsPendingCommand {
            commandTimeoutTasks[deviceID]?.cancel()
            commandTimeoutTasks[deviceID] = nil
            confirmationRefreshTasks[deviceID]?.cancel()
            confirmationRefreshTasks[deviceID] = nil
        }

        guard confirmsPendingCommand || !state.pendingDeviceIDs.contains(deviceID) else { return }
        // A light that answers has not necessarily taken the change that
        // failed. The failure stands until a reading shows what was asked.
        let outstanding = state.failedExpectations[deviceID]
        let stillUnapplied = (wasRecovering || !confirmsPendingCommand)
            && outstanding.map { !$0.matches(ReportedDeviceState(confirmedState)) } ?? false
        // A layout send in flight is not settled by a status reading either.
        let awaitingLayout = !confirmsPendingCommand && state.unreadableLayoutIDs.contains(deviceID)
        updateState {
            if confirmsPendingCommand {
                state.pendingDeviceIDs.remove(deviceID)
                state.expectedStates.removeValue(forKey: deviceID)
                state.recoveringDeviceIDs.remove(deviceID)
            }
            state.confirmedStates[deviceID] = confirmedState
            let retryCount = state.commandStates[deviceID]?.retryCount ?? 0
            if stillUnapplied {
                state.commandStates[deviceID] = DeviceCommandState(
                    lifecycle: .timedOut,
                    summary: "Answering, but the last change is not on the light",
                    updatedAt: now(),
                    retryCount: retryCount
                )
            } else if awaitingLayout {
                if state.commandStates[deviceID]?.phase == .failed {
                    state.failedExpectations.removeValue(forKey: deviceID)
                    state.commandStates[deviceID] = DeviceCommandState(
                        lifecycle: .sent, summary: "Sent", updatedAt: now(), retryCount: retryCount)
                }
            } else {
                state.failedExpectations.removeValue(forKey: deviceID)
                state.commandStates[deviceID] = DeviceCommandState(
                    lifecycle: confirmsPendingCommand ? .applied : .confirmed,
                    summary: confirmsPendingCommand ? "Confirmed by light" : "Confirmed",
                    updatedAt: now(),
                    retryCount: retryCount
                )
            }
        }
        if !stillUnapplied { issuedCommands[deviceID] = nil }

        guard confirmsPendingCommand, !stillUnapplied else { return }
        settlingTasks[deviceID]?.cancel()
        settlingTasks[deviceID] = Task { @MainActor [weak self] in
            guard let self, await self.awaitDelay(self.timing.appliedDisplayNanoseconds),
                  self.state.commandStates[deviceID]?.phase == .applied else { return }
            self.updateState {
                let settled = self.settledLifecycle(deviceID)
                self.state.commandStates[deviceID] = DeviceCommandState(
                    lifecycle: settled,
                    summary: settled == .confirmed ? "Confirmed" : "Sent",
                    updatedAt: self.now(),
                    retryCount: self.state.commandStates[deviceID]?.retryCount ?? 0
                )
            }
        }
    }

    func fail(deviceIDs: Set<String>, summary: String) {
        guard !deviceIDs.isEmpty else { return }
        for deviceID in deviceIDs {
            commandTimeoutTasks[deviceID]?.cancel()
            commandTimeoutTasks[deviceID] = nil
            confirmationRefreshTasks[deviceID]?.cancel()
            confirmationRefreshTasks[deviceID] = nil
        }
        updateState {
            for deviceID in deviceIDs {
                state.pendingDeviceIDs.remove(deviceID)
                keepFailedExpectation(deviceID)
                state.recoveringDeviceIDs.remove(deviceID)
                state.commandStates[deviceID] = DeviceCommandState(
                    lifecycle: .failed,
                    summary: summary,
                    updatedAt: now(),
                    retryCount: state.commandStates[deviceID]?.retryCount ?? 0
                )
            }
        }
    }

    @discardableResult
    func cancel(deviceIDs requestedIDs: Set<String>? = nil) -> Set<String> {
        let taskDeviceIDs = Set(commandTasks.keys.map { key in
            key.split(separator: "|", maxSplits: 1).first.map(String.init) ?? key
        })
        let deviceIDs = requestedIDs ?? state.pendingDeviceIDs.union(taskDeviceIDs)
        guard !deviceIDs.isEmpty else { return [] }

        for deviceID in deviceIDs {
            cancelTasks(for: deviceID)
            issuedCommands[deviceID] = nil
        }
        updateState {
            for deviceID in deviceIDs {
                state.pendingDeviceIDs.remove(deviceID)
                state.expectedStates.removeValue(forKey: deviceID)
                state.failedExpectations.removeValue(forKey: deviceID)
                state.unreadableLayoutIDs.remove(deviceID)
                state.recoveringDeviceIDs.remove(deviceID)
                state.commandStates[deviceID] = DeviceCommandState(
                    lifecycle: .cancelled,
                    summary: "Cancelled",
                    updatedAt: now(),
                    retryCount: state.commandStates[deviceID]?.retryCount ?? 0
                )
            }
        }
        return deviceIDs
    }

    func retry(
        deviceID: String,
        refresh: @escaping @MainActor () -> Void,
        timedOut: @escaping @MainActor () -> Void
    ) {
        updateState {
            state.pendingDeviceIDs.insert(deviceID)
            if state.expectedStates[deviceID] == nil {
                state.recoveringDeviceIDs.insert(deviceID)
            }
            state.commandStates[deviceID] = DeviceCommandState(
                lifecycle: .sending,
                summary: "Checking confirmed state",
                updatedAt: now(),
                retryCount: (state.commandStates[deviceID]?.retryCount ?? 0) + 1
            )
        }
        startTimeout(deviceID: deviceID, summary: "state refresh", timedOut: timedOut)
        refresh()
    }

    func recover(
        deviceID: String,
        timedOut: @escaping @MainActor () -> Void = {},
        refresh: @escaping @MainActor () -> Void
    ) {
        cancelTasks(for: deviceID)
        updateState {
            // Asking whether the light is there does not give up on what it
            // was last asked to do.
            keepFailedExpectation(deviceID)
            state.pendingDeviceIDs.insert(deviceID)
            state.recoveringDeviceIDs.insert(deviceID)
            state.commandStates[deviceID] = DeviceCommandState(
                lifecycle: .sending,
                summary: "Checking connection",
                updatedAt: now()
            )
        }
        startTimeout(deviceID: deviceID, summary: "connection check", timedOut: timedOut)
        refresh()
    }

    /// Records a layout the light cannot report back. It ends as `.sent`, and
    /// stays there through later status readings, until the light is given a
    /// solid colour or reads the layout back (`confirmLayout`).
    func recordUnconfirmedSend(deviceID: String, summary: String) {
        settlingTasks[deviceID]?.cancel()
        updateState {
            state.failedExpectations.removeValue(forKey: deviceID)
            state.unreadableLayoutIDs.insert(deviceID)
            state.commandStates[deviceID] = DeviceCommandState(
                lifecycle: .sending,
                summary: summary,
                updatedAt: now(),
                retryCount: state.commandStates[deviceID]?.retryCount ?? 0
            )
        }
        settlingTasks[deviceID] = Task { @MainActor [weak self] in
            guard let self, await self.awaitDelay(self.timing.unconfirmedAppliedNanoseconds),
                  self.state.commandStates[deviceID]?.phase == .sending else { return }
            self.updateState {
                self.state.commandStates[deviceID] = DeviceCommandState(
                    lifecycle: .applied,
                    summary: summary,
                    updatedAt: self.now(),
                    retryCount: self.state.commandStates[deviceID]?.retryCount ?? 0
                )
            }
            guard await self.awaitDelay(self.timing.appliedDisplayNanoseconds),
                  self.state.commandStates[deviceID]?.phase == .applied else { return }
            self.updateState {
                self.state.commandStates[deviceID] = DeviceCommandState(
                    lifecycle: .sent,
                    summary: "Sent",
                    updatedAt: self.now(),
                    retryCount: self.state.commandStates[deviceID]?.retryCount ?? 0
                )
            }
        }
    }

    /// The light read back the layout it was sent, so it is confirmed after
    /// all. Ignored while another command is still being checked.
    func confirmLayout(deviceID: String) {
        guard state.unreadableLayoutIDs.contains(deviceID) else { return }
        updateState {
            state.unreadableLayoutIDs.remove(deviceID)
            guard !state.pendingDeviceIDs.contains(deviceID) else { return }
            state.commandStates[deviceID] = DeviceCommandState(
                lifecycle: .confirmed,
                summary: "Confirmed",
                updatedAt: now(),
                retryCount: state.commandStates[deviceID]?.retryCount ?? 0
            )
        }
    }

    /// Where a finished command settles: confirmed, unless part of what was
    /// sent is a layout the light has no way to report.
    private func settledLifecycle(_ deviceID: String) -> CommandLifecyclePhase {
        state.unreadableLayoutIDs.contains(deviceID) ? .sent : .confirmed
    }

    /// Moves what a command asked for aside when it fails. A connection check
    /// asks for nothing, so it leaves the request it was checking on in place.
    private func keepFailedExpectation(_ deviceID: String) {
        if let expected = state.expectedStates.removeValue(forKey: deviceID) {
            state.failedExpectations[deviceID] = expected
        }
    }

    /// Solid colour and white commands replace a layout; power and level
    /// leave it on the light.
    private static func replacesLayout(_ coalescingKey: String) -> Bool {
        coalescingKey == "color" || coalescingKey == "kelvin"
    }

    func resumePendingCommand(
        deviceID: String,
        refresh: @escaping @MainActor () -> Void,
        timedOut: @escaping @MainActor () -> Void
    ) {
        scheduleConfirmationRefresh(deviceID: deviceID, refresh: refresh)
        startTimeout(deviceID: deviceID, summary: "restored pending command", timedOut: timedOut)
    }

    func cancelAllTasks(clearPendingAndExpectations: Bool) {
        commandTasks.values.forEach { $0.cancel() }
        commandTimeoutTasks.values.forEach { $0.cancel() }
        confirmationRefreshTasks.values.forEach { $0.cancel() }
        settlingTasks.values.forEach { $0.cancel() }
        commandTasks = [:]
        commandTaskTokens = [:]
        commandTimeoutTasks = [:]
        confirmationRefreshTasks = [:]
        settlingTasks = [:]

        if clearPendingAndExpectations {
            updateState {
                state.pendingDeviceIDs = []
                state.expectedStates = [:]
                state.recoveringDeviceIDs = []
            }
        }
        issuedCommands = [:]
    }

    func restore(_ restoredState: State) {
        cancelAllTasks(clearPendingAndExpectations: false)
        updateState { state = restoredState }
    }

    private func scheduleConfirmationRefresh(
        deviceID: String,
        refresh: @escaping @MainActor () -> Void
    ) {
        confirmationRefreshTasks[deviceID]?.cancel()
        confirmationRefreshTasks[deviceID] = Task { @MainActor [weak self] in
            guard let self, await self.awaitDelay(self.timing.confirmationRefreshNanoseconds) else { return }
            refresh()
        }
    }

    private func startTimeout(
        deviceID: String,
        summary: String,
        timedOut: @escaping @MainActor () -> Void
    ) {
        commandTimeoutTasks[deviceID]?.cancel()
        commandTimeoutTasks[deviceID] = Task { @MainActor [weak self] in
            guard let self, await self.awaitDelay(self.timing.commandTimeoutNanoseconds),
                  self.state.commandStates[deviceID]?.phase == .sending else { return }
            self.updateState {
                self.state.pendingDeviceIDs.remove(deviceID)
                self.keepFailedExpectation(deviceID)
                self.state.recoveringDeviceIDs.remove(deviceID)
                self.state.commandStates[deviceID] = DeviceCommandState(
                    lifecycle: .timedOut,
                    summary: "No confirmation: \(summary)",
                    updatedAt: self.now(),
                    retryCount: (self.state.commandStates[deviceID]?.retryCount ?? 0) + 1
                )
            }
            timedOut()
        }
    }

    private func cancelTasks(for deviceID: String) {
        for key in commandTasks.keys.filter({ $0.hasPrefix("\(deviceID)|") }) {
            commandTasks[key]?.cancel()
            commandTasks[key] = nil
            commandTaskTokens[key] = nil
        }
        commandTimeoutTasks[deviceID]?.cancel()
        commandTimeoutTasks[deviceID] = nil
        confirmationRefreshTasks[deviceID]?.cancel()
        confirmationRefreshTasks[deviceID] = nil
        settlingTasks[deviceID]?.cancel()
        settlingTasks[deviceID] = nil
    }

    private func finishCommandTask(_ taskKey: String, token: UUID) {
        guard commandTaskTokens[taskKey] == token else { return }
        commandTasks[taskKey] = nil
        commandTaskTokens[taskKey] = nil
    }

    private func awaitDelay(_ nanoseconds: UInt64) async -> Bool {
        guard nanoseconds > 0 else { return !Task.isCancelled }
        do {
            try await sleep(nanoseconds)
            return !Task.isCancelled
        } catch {
            return false
        }
    }

    private func updateState(_ mutation: () -> Void) {
        onChange?()
        mutation()
    }
}
