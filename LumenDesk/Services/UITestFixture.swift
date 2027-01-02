#if DEBUG
import Foundation

/// A launch for the UI tests: simulated lights that answer, and storage and
/// preferences in a folder of their own that outlives a relaunch. It opens no
/// socket, browses no network and reads no Keychain. Debug builds only, and
/// only when the test passes these in the environment.
struct UITestFixture {
    static let idKey = "LUMENDESK_UI_FIXTURE"
    static let scenarioKey = "LUMENDESK_UI_SCENARIO"

    enum Scenario: String {
        /// Never opened before: no rooms, nothing found.
        case fresh
        /// Set up already: Bedroom, holding every simulated light.
        case bedroom
    }

    let id: String
    let scenario: Scenario
    let defaults: UserDefaults

    static let current: UITestFixture? = {
        let environment = ProcessInfo.processInfo.environment
        guard let id = environment[idKey], !id.isEmpty,
              let defaults = UserDefaults(suiteName: "LumenDesk.UITest.\(id)") else { return nil }
        return UITestFixture(id: id, scenario: environment[scenarioKey].flatMap(Scenario.init) ?? .fresh, defaults: defaults)
    }()

    static let bulbs = ["Bedside", "Lamp", "Shelf", "Desk"]
    static let strip = "Strip"
    /// What Desk is called in the bedroom, to find out what a name does to a row.
    static let longName = "Reading lamp behind the big green armchair by the window"

    @MainActor
    func makeManager() -> LightManager {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("LumenDesk-UITest-\(id)", isDirectory: true)
        let store = PersistenceStore(fileURL: folder.appendingPathComponent("RoomCanvas.sqlite3"))
        if scenario == .bedroom, store.load().rooms.isEmpty {
            var state = PersistedApplicationState()
            let ids = Self.bulbs.map { "lifx:\(Self.address($0))" } + ["govee:\(Self.address(Self.strip))"]
            let bedroom = Room(name: "Bedroom", lightIDs: ids)
            state.rooms = [bedroom]
            // Exercise the optional guide and its saved preference.
            defaults.set(RoomGuide.bedroom.rawValue, forKey: RoomGuide.key(for: bedroom.id))
            state.customNames = [ids[ids.count - 1]: Self.strip, "lifx:\(Self.address("Desk"))": Self.longName]
            try? store.save(state)
            defaults.set(true, forKey: "LumenDesk.hasOnboarded.v1")
        }
        return LightManager(
            defaults: defaults, persistenceStore: store,
            nanoleafClient: NanoleafClient(credentials: NoCredentials(), browsesNetwork: false),
            transports: LightTransportFactory(lifx: { SimulatedBulbs(names: Self.bulbs) },
                                              govee: { _ in SimulatedStrip(name: Self.strip) }))
    }

    static func address(_ name: String) -> String {
        let hex = name.utf8.map { String(format: "%02x", $0) }.joined()
        return String((hex + "000000000000").prefix(12))
    }
}

private struct NoCredentials: NanoleafCredentialStoring {
    func load() throws -> [NanoleafPairing] { [] }
    func save(_ pairings: [NanoleafPairing]) throws {}
}

/// LIFX bulbs that do what they are told and say so.
private final class SimulatedBulbs: LIFXCommanding {
    private struct Bulb {
        let name: String
        var color = LIFXHSBK(hue: 0, saturation: 0, brightness: 36_044, kelvin: 3_500)
        var isOn = true
    }

    weak var delegate: LIFXClientDelegate?
    let musicMetrics = MusicDispatchMetrics()
    private var bulbs: [String: Bulb]

    init(names: [String]) {
        bulbs = Dictionary(uniqueKeysWithValues: names.map { (UITestFixture.address($0), Bulb(name: $0)) })
    }

    func discover() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
            guard let self else { return }
            for (index, mac) in self.bulbs.keys.sorted().enumerated() {
                self.delegate?.lifxDiscovered(macHex: mac, address: "192.0.2.\(10 + index)")
                self.delegate?.lifxDidIdentify(macHex: mac, vendorID: 1, productID: 27)
                self.refresh(macHex: mac)
            }
        }
    }

    func refresh(macHex: String) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            guard let self, let bulb = self.bulbs[macHex] else { return }
            self.delegate?.lifxDidUpdate(macHex: macHex, label: bulb.name, color: bulb.color, isOn: bulb.isOn)
        }
    }

    func refreshMatrix(macHex: String) {}
    func setPower(macHex: String, on: Bool) { bulbs[macHex]?.isOn = on; refresh(macHex: macHex) }
    func setColor(macHex: String, color: LIFXHSBK, durationMS: UInt32, musicTimestamp: TimeInterval?) {
        bulbs[macHex]?.color = color
        refresh(macHex: macHex)
    }
    func setMatrixColors(macHex: String, colors: [LIFXHSBK], width: Int, durationMS: UInt32, musicTimestamp: TimeInterval?) {}
}

/// A Govee strip that stores its own segment layout.
private final class SimulatedStrip: GoveeCommanding {
    weak var delegate: GoveeClientDelegate?
    let musicMetrics = MusicDispatchMetrics()
    private let deviceID: String
    private var isOn = true
    private var percent = 55
    private var rgb = (r: 255, g: 255, b: 255)

    init(name: String) { deviceID = UITestFixture.address(name) }

    func discover() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
            guard let self else { return }
            self.delegate?.goveeDiscovered(deviceID: self.deviceID, address: "192.0.2.50", sku: "H619A")
            self.refresh(deviceID: self.deviceID)
        }
    }

    func refresh(deviceID: String) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            guard let self else { return }
            self.delegate?.goveeDidUpdate(deviceID: self.deviceID, isOn: self.isOn, brightness: self.percent,
                                          r: self.rgb.r, g: self.rgb.g, b: self.rgb.b, kelvin: 0)
        }
    }

    func setPower(deviceID: String, on: Bool) { isOn = on; refresh(deviceID: deviceID) }
    func setBrightness(deviceID: String, percent: Int) { self.percent = percent; refresh(deviceID: deviceID) }
    func setColor(deviceID: String, r: Int, g: Int, b: Int, kelvin: Int) { rgb = (r, g, b); refresh(deviceID: deviceID) }
    func setRazerMode(deviceID: String, on: Bool) {}
    func sendRazerFrame(deviceID: String, colors: [(r: Int, g: Int, b: Int)], blend: Bool) {}
    func sendMusicColor(deviceID: String, r: Int, g: Int, b: Int) {}
    func cancelMusicFrames(deviceID: String) {}
    func applySegments(deviceID: String, packets: [[UInt8]], chunkSize: Int) {}
}
#endif
