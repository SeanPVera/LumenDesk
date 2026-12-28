import Foundation
import SwiftUI
import XCTest
@testable import LumenDesk

/// Records what LIFX lights are asked to do and answers for them on request.
/// Nothing here opens a socket.
final class RecordingLIFX: LIFXCommanding {
    enum Command: Equatable {
        case power(Bool)
        case color(LIFXHSBK)
        case matrix(count: Int)
    }

    weak var delegate: LIFXClientDelegate?
    let musicMetrics = MusicDispatchMetrics()
    private(set) var log: [(light: String, command: Command)] = []
    private(set) var discoveries = 0
    /// Answers every state request and every command from what it was told,
    /// as a light would. Off, it stays silent.
    var answering: Set<String> = []
    private var state: [String: (color: LIFXHSBK, isOn: Bool, label: String)] = [:]

    var lights: Set<String> { Set(log.map(\.light)) }
    func commands(to light: String) -> [Command] { log.filter { $0.light == light }.map(\.command) }
    func clear() { log = [] }

    func discover() { discoveries += 1 }
    func refresh(macHex: String) { if answering.contains(macHex) { report(macHex) } }
    func refreshMatrix(macHex: String) {}
    func setPower(macHex: String, on: Bool) {
        log.append((macHex, .power(on)))
        if answering.contains(macHex) { state[macHex]?.isOn = on }
    }
    func setColor(macHex: String, color: LIFXHSBK, durationMS: UInt32, musicTimestamp: TimeInterval?) {
        log.append((macHex, .color(color)))
        if answering.contains(macHex) { state[macHex]?.color = color }
    }
    func setMatrixColors(macHex: String, colors: [LIFXHSBK], width: Int, durationMS: UInt32, musicTimestamp: TimeInterval?) {
        log.append((macHex, .matrix(count: colors.count)))
    }

    func setReported(_ mac: String, color: LIFXHSBK, isOn: Bool, label: String) { state[mac] = (color, isOn, label) }
    /// Sends the light's own state back, unasked.
    func report(_ mac: String) {
        guard let state = state[mac] else { return }
        delegate?.lifxDidUpdate(macHex: mac, label: state.label, color: state.color, isOn: state.isOn)
    }
}

final class RecordingGovee: GoveeCommanding {
    enum Command: Equatable {
        case power(Bool)
        case brightness(Int)
        case color(r: Int, g: Int, b: Int, kelvin: Int)
        case streamMode(Bool)
        case streamFrame
        /// A layout written to the light's own memory.
        case storedLayout
    }

    weak var delegate: GoveeClientDelegate?
    let musicMetrics = MusicDispatchMetrics()
    private(set) var log: [(light: String, command: Command)] = []

    var lights: Set<String> { Set(log.map(\.light)) }
    func commands(to light: String) -> [Command] { log.filter { $0.light == light }.map(\.command) }
    func clear() { log = [] }

    func discover() {}
    func refresh(deviceID: String) {}
    func setPower(deviceID: String, on: Bool) { log.append((deviceID, .power(on))) }
    func setBrightness(deviceID: String, percent: Int) { log.append((deviceID, .brightness(percent))) }
    func setColor(deviceID: String, r: Int, g: Int, b: Int, kelvin: Int) {
        log.append((deviceID, .color(r: r, g: g, b: b, kelvin: kelvin)))
    }
    func setRazerMode(deviceID: String, on: Bool) { log.append((deviceID, .streamMode(on))) }
    func sendRazerFrame(deviceID: String, colors: [(r: Int, g: Int, b: Int)], blend: Bool) { log.append((deviceID, .streamFrame)) }
    func sendMusicColor(deviceID: String, r: Int, g: Int, b: Int) { log.append((deviceID, .color(r: r, g: g, b: b, kelvin: 0))) }
    func cancelMusicFrames(deviceID: String) {}
    func applySegments(deviceID: String, packets: [[UInt8]], chunkSize: Int) { log.append((deviceID, .storedLayout)) }
}

/// Real SQLite storage in a temporary folder that can be told the disk is
/// full. Reopening it reads back exactly what was written.
final class FlakyStore: ApplicationPersistence {
    let fileURL: URL
    private let store: PersistenceStore
    var isFull = false
    private(set) var refusals = 0

    init(fileURL: URL = temporaryPersistenceFileURL()) {
        self.fileURL = fileURL
        store = PersistenceStore(fileURL: fileURL)
    }

    /// The same file, opened afresh, as the next launch would.
    func reopened() -> FlakyStore { FlakyStore(fileURL: fileURL) }

    func load() -> PersistedApplicationState { store.load() }
    func save(_ state: PersistedApplicationState) throws {
        if isFull {
            refusals += 1
            throw CocoaError(.fileWriteOutOfSpace)
        }
        try store.save(state)
    }
    func exportConfiguration(from state: PersistedApplicationState) throws -> Data {
        try store.exportConfiguration(from: state)
    }
    func importingConfiguration(from data: Data, into current: PersistedApplicationState) throws -> PersistedApplicationState {
        try store.importingConfiguration(from: data, into: current)
    }
}

/// A live-mode manager over recording transports, an isolated store, isolated
/// defaults and in-memory credentials: everything the app has except a network.
@MainActor
final class LightRig {
    let manager: LightManager
    let lifx = RecordingLIFX()
    let govee = RecordingGovee()
    let store: FlakyStore
    let defaults: UserDefaults
    /// How often the app has opened its network clients.
    var transportsOpened: Int { opened.count }
    private let opened: Counter
    private final class Counter { var count = 0 }

    static let suite = "LumenDeskTests.Rig."

    init(store: FlakyStore = FlakyStore(), defaults: UserDefaults? = nil, connected: Bool = true,
         music: AudioReactiveSessionController? = nil) {
        self.store = store
        self.defaults = defaults ?? UserDefaults(suiteName: Self.suite + UUID().uuidString)!
        // Short enough to watch a command live and die; never the wall clock
        // a person would wait on.
        let timing = CommandCoordinator.Timing(
            defaultDebounceNanoseconds: 1_000_000, confirmationRefreshNanoseconds: 20_000_000,
            commandTimeoutNanoseconds: 120_000_000, appliedDisplayNanoseconds: 1_000_000,
            simulatedResultNanoseconds: 1_000_000, unconfirmedAppliedNanoseconds: 1_000_000)
        let opened = Counter()
        self.opened = opened
        manager = LightManager(
            defaults: self.defaults, persistenceStore: store,
            commandCoordinator: CommandCoordinator(timing: timing), musicModeController: music,
            nanoleafClient: NanoleafClient(credentials: InMemoryShapesCredentials(), browsesNetwork: false),
            transports: LightTransportFactory(lifx: { [lifx] in opened.count += 1; return lifx },
                                              govee: { [govee] _ in opened.count += 1; return govee }),
            debugLog: DebugLog())
        if connected {
            lifx.delegate = manager
            govee.delegate = manager
            manager.lifx = lifx
            manager.govee = govee
        }
    }

    /// The app closed and opened again over the same files and settings.
    func relaunched(connected: Bool = true) -> LightRig {
        manager.persistApplicationState()
        return LightRig(store: store.reopened(), defaults: defaults, connected: connected)
    }

    static func mac(_ name: String) -> String {
        let hex = name.utf8.map { String(format: "%02x", $0) }.joined()
        return String((hex + "000000000000").prefix(12))
    }

    /// Discovers a LIFX bulb that reports the given state, and forgets the
    /// setup traffic.
    @discardableResult
    func addLIFX(_ name: String, on: Bool = true, brightness: Double = 0.55, productID: UInt32? = nil,
                 answering: Bool = true) async throws -> LightDevice {
        let mac = Self.mac(name)
        lifx.setReported(mac, color: Self.hsbk(brightness: brightness), isOn: on, label: name)
        if answering { lifx.answering.insert(mac) }
        manager.lifxDiscovered(macHex: mac, address: "192.0.2.\(10 + manager.devices.count)")
        if let productID { manager.lifxDidIdentify(macHex: mac, vendorID: 1, productID: productID) }
        try await settle()
        lifx.report(mac)
        try await settle()
        lifx.clear()
        return try XCTUnwrap(manager.device(withID: "lifx:\(mac)"))
    }

    @discardableResult
    func addGovee(_ name: String, sku: String?, on: Bool = true) async throws -> LightDevice {
        let id = Self.mac(name)
        manager.goveeDiscovered(deviceID: id, address: "192.0.2.\(110 + manager.devices.count)", sku: sku)
        try await settle()
        manager.goveeDidUpdate(deviceID: id, isOn: on, brightness: 50, r: 255, g: 255, b: 255, kelvin: 0)
        try await settle()
        let device = try XCTUnwrap(manager.device(withID: "govee:\(id)"))
        manager.setCustomName(device.id, name: name)
        govee.clear()
        return device
    }

    /// A room holding these lights, saved.
    @discardableResult
    func room(_ name: String, _ lights: [LightDevice]) throws -> Room {
        let id = try XCTUnwrap(manager.addRoom(named: name))
        manager.assign(lightIDs: Set(lights.map(\.id)), toRoom: id)
        return try XCTUnwrap(manager.rooms.first { $0.id == id })
    }

    static func hsbk(brightness: Double, hue: Double = 0, saturation: Double = 0, kelvin: UInt16 = 3_500) -> LIFXHSBK {
        LIFXHSBK(hue: UInt16(hue * 65_535), saturation: UInt16(saturation * 65_535),
                 brightness: UInt16(brightness * 65_535), kelvin: kelvin)
    }

    /// Delegate callbacks reach the manager through a hop to the main actor.
    func settle() async throws { try await Task.sleep(nanoseconds: 8_000_000) }

    /// Until everything asked for has been sent, and then a little longer for
    /// anything that should not have been.
    func quiet() async throws {
        for _ in 0..<200 where !manager.pendingBrightnessDeviceIDsForTesting.isEmpty
            || manager.devices.contains(where: { manager.commandState(for: $0.id).phase == .queued }) {
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        try await Task.sleep(nanoseconds: 40_000_000)
    }

    func waitUntil(_ what: String, _ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<300 {
            if condition() { return }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTFail("Timed out waiting for \(what)", file: file, line: line)
    }
}
