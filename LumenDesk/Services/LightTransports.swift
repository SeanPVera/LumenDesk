import Foundation

// MARK: - Vendor transport seams
//
// `LightManager` talks to LIFX and Govee through these two protocols, so a
// test can stand a recording transport in for the socket clients and assert
// exactly which lights were sent what. `LIFXClient` and `GoveeClient` are the
// only production conformers and their packets are untouched.

protocol LIFXCommanding: AnyObject {
    var delegate: LIFXClientDelegate? { get set }
    var musicMetrics: MusicDispatchMetrics { get }
    func discover()
    func refresh(macHex: String)
    func refreshMatrix(macHex: String)
    func setPower(macHex: String, on: Bool)
    func setColor(macHex: String, color: LIFXHSBK, durationMS: UInt32, musicTimestamp: TimeInterval?)
    func setMatrixColors(macHex: String, colors: [LIFXHSBK], width: Int,
                         durationMS: UInt32, musicTimestamp: TimeInterval?)
}

extension LIFXCommanding {
    func setColor(macHex: String, color: LIFXHSBK, durationMS: UInt32 = 200) {
        setColor(macHex: macHex, color: color, durationMS: durationMS, musicTimestamp: nil)
    }

    func setMatrixColors(macHex: String, colors: [LIFXHSBK], width: Int, durationMS: UInt32 = 250) {
        setMatrixColors(macHex: macHex, colors: colors, width: width,
                        durationMS: durationMS, musicTimestamp: nil)
    }
}

protocol GoveeCommanding: AnyObject {
    var delegate: GoveeClientDelegate? { get set }
    var musicMetrics: MusicDispatchMetrics { get }
    func discover()
    func refresh(deviceID: String)
    func setPower(deviceID: String, on: Bool)
    func setBrightness(deviceID: String, percent: Int)
    func setColor(deviceID: String, r: Int, g: Int, b: Int, kelvin: Int)
    func setRazerMode(deviceID: String, on: Bool)
    func sendRazerFrame(deviceID: String, colors: [(r: Int, g: Int, b: Int)], blend: Bool)
    func sendMusicColor(deviceID: String, r: Int, g: Int, b: Int)
    func cancelMusicFrames(deviceID: String)
    func applySegments(deviceID: String, packets: [[UInt8]], chunkSize: Int)
}

extension GoveeCommanding {
    func applySegments(deviceID: String, packets: [[UInt8]]) {
        applySegments(deviceID: deviceID, packets: packets, chunkSize: 6)
    }
}

extension LIFXClient: LIFXCommanding {}
extension GoveeClient: GoveeCommanding {}

/// Opens the vendor clients. Nothing is opened until `LightManager.start`, so
/// a manager given other transports never touches the network.
struct LightTransportFactory {
    var lifx: () throws -> LIFXCommanding
    var govee: (DebugLog) throws -> GoveeCommanding

    static let live = LightTransportFactory(lifx: { try LIFXClient() }, govee: { try GoveeClient(debugLog: $0) })
}
