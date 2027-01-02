import Foundation

extension CodingUserInfoKey {
    /// Set on the decoder when the reading is known to come from a
    /// single-emitter Essentials bulb. A bulb reports a subset of the panel
    /// controller's state in its own ranges, so its decode clamps and defaults
    /// where the strict panel decode rejects. Absent (the default) keeps the
    /// strict panel validation that catches a genuinely malformed reading.
    static let nanoleafSingleEmitter = CodingUserInfoKey(rawValue: "lumendesk.nanoleaf.singleEmitter")!
}

struct NanoleafEndpoint: Codable, Equatable {
    let host: String
    let port: Int

    init(host: String, port: Int = 16021) throws {
        let host = host.trimmingCharacters(in: .whitespacesAndNewlines)
        // Accept an address/Bonjour hostname, never a URL with credentials,
        // path, query or fragment. The port is a separate, validated field.
        guard !host.isEmpty, (1...65535).contains(port),
              host.rangeOfCharacter(from: CharacterSet(charactersIn: "/?#@\\ \t\n\r")) == nil,
              !host.contains(":") || host.filter({ $0 == ":" }).count > 1,
              Self.isPermittedLocalOrLANHost(host) else {
            throw NanoleafError.invalidAddress
        }
        self.host = host
        self.port = port
        _ = try url(path: "/api/v1/new")
    }

    static func isPermittedLocalOrLANHost(_ rawHost: String) -> Bool {
        let lower = rawHost.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        guard !lower.isEmpty, lower != "localhost", !lower.hasSuffix(".localhost"),
              lower != "::1", lower != "0.0.0.0", lower != "::" else {
            return false
        }
        if let ipv4 = LocalSubnet.ipv4Address(from: lower) {
            let a = (ipv4 >> 24) & 0xFF
            let b = (ipv4 >> 16) & 0xFF
            let c = (ipv4 >> 8) & 0xFF
            // Reject loopback (127.0.0.0/8) and link-local cloud metadata (169.254.0.0/16)
            if a == 127 || (a == 169 && b == 254) { return false }
            // Permit RFC1918 private ranges and RFC5737 TEST-NET documentation blocks
            if a == 10 { return true }
            if a == 172 && (16...31).contains(b) { return true }
            if a == 192 && b == 168 { return true }
            if a == 192 && b == 0 && c == 2 { return true }
            if a == 198 && b == 51 && c == 100 { return true }
            if a == 203 && b == 0 && c == 113 { return true }
            return false
        }
        if lower.contains(":") {
            // Permit IPv6 ULA (fc00::/7 -> fc.. or fd..) and link-local (fe80::/10)
            return lower.hasPrefix("fc") || lower.hasPrefix("fd") || lower.hasPrefix("fe80:")
        }
        let trimmedDots = lower.hasSuffix(".") ? String(lower.dropLast()) : lower
        if !trimmedDots.contains(".") {
            return true
        }
        for suffix in [".local", ".lan", ".home", ".internal", ".localdomain"] {
            if trimmedDots.hasSuffix(suffix) { return true }
        }
        return false
    }

    func url(path: String) throws -> URL {
        var parts = URLComponents()
        parts.scheme = "http"
        parts.host = host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host
        parts.port = port
        parts.path = path
        guard let url = parts.url else { throw NanoleafError.invalidAddress }
        return url
    }
}

/// The Nanoleaf products LumenDesk drives over the local OpenAPI, read from
/// the controller's `model`. `shapes` and `lightPanels` are driven panel by
/// panel and share the same static `animData`, differing in panel shape,
/// live-stream protocol and touch; `essentials` is a single-emitter bulb with
/// no panels, geometry or stream, driven entirely through `state`.
enum NanoleafProductFamily: String, Codable, Equatable {
    /// NL42.
    case shapes
    /// NL22: the original Aurora triangles, sold as Light Panels since 2018.
    case lightPanels
    /// NL75 (Essentials A19/E26 Wi-Fi bulb). A single light, not a wall.
    case essentials

    init?(model: String?) {
        guard let model else { return nil }
        let code = model.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        switch code {
        case "NL42": self = .shapes
        case "NL22": self = .lightPanels
        default:
            // The Wi-Fi Essentials bulb reports an NL75-family model (NL75K1,
            // sometimes carrying a packaging suffix such as NL75K1E100). The
            // exact string the firmware returns isn't documented, so match the
            // family by prefix. The Matter-over-Thread Essentials bulbs expose
            // no HTTP OpenAPI and never reach this code path.
            if code.hasPrefix("NL75") { self = .essentials } else { return nil }
        }
    }

    /// Short product name for headings and device rows.
    var displayName: String {
        switch self {
        case .shapes: return "Shapes"
        case .lightPanels: return "Aurora"
        case .essentials: return "Essentials"
        }
    }

    /// External control version, or nil for a fixture with no panel stream.
    /// Shapes accept only v2. Light Panels are documented with v1, the version
    /// they assume when none is named, and v1 is what OpenRGB drives them with,
    /// so LumenDesk uses it there. An Essentials bulb is a single emitter
    /// driven through `state`, never external control.
    var streamProtocol: NanoleafStreamProtocol? {
        switch self {
        case .shapes: return .v2
        case .lightPanels: return .v1
        case .essentials: return nil
        }
    }

    /// Whether the panels sense touch. The OpenAPI's touch events come from
    /// Canvas and Shapes; Light Panels and Essentials bulbs have no touch
    /// hardware.
    var sensesTouch: Bool { self == .shapes }
}

struct NanoleafCandidate: Identifiable, Equatable {
    let id: String
    let name: String
    let endpoint: NanoleafEndpoint
    let model: String?
}

/// Kept only in Keychain, never in an exported LumenDesk configuration.
struct NanoleafPairing: Codable, Equatable {
    let serial: String
    var serviceID: String?
    var name: String
    var endpoint: NanoleafEndpoint
    let token: String
}

struct NanoleafAppearance: Codable, Equatable {
    var colorMode: String
    var effect: String?
}

struct NanoleafInfo: Decodable {
    struct Value<T: Decodable>: Decodable { let value: T }
    struct State: Decodable {
        let on: Value<Bool>
        let brightness: Value<Int>
        let hue: Value<Int>
        let sat: Value<Int>
        let ct: Value<Int>
        let colorMode: String

        private enum CodingKeys: String, CodingKey { case on, brightness, hue, sat, ct, colorMode }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            // Power, brightness, colour and mode are required for every Nanoleaf
            // product. A reading that omits one is genuinely unreadable, and
            // inventing a value — an "off" bulb that is really lit, say — would
            // misrepresent the fixture, so nothing here defaults a channel the
            // device left out. A single-emitter bulb differs from a panel only
            // in its ranges and in the colour temperature it reports, so it
            // alone clamps an out-of-range channel instead of rejecting the
            // reading, and tolerates a colour temperature it does not report in
            // a colour mode.
            on = try container.decode(Value<Bool>.self, forKey: .on)
            let rawBrightness = try container.decode(Value<Int>.self, forKey: .brightness)
            let rawHue = try container.decode(Value<Int>.self, forKey: .hue)
            let rawSat = try container.decode(Value<Int>.self, forKey: .sat)
            colorMode = try container.decode(String.self, forKey: .colorMode)

            if decoder.userInfo[.nanoleafSingleEmitter] as? Bool == true {
                brightness = Value(value: Self.clamp(rawBrightness.value, 0...100))
                hue = Value(value: Self.clamp(rawHue.value, 0...360))
                sat = Value(value: Self.clamp(rawSat.value, 0...100))
                // In a colour mode a bulb is expected to report no usable colour
                // temperature (observed as 0 on the hardware this path was
                // written for); fall back to a neutral white, which only takes
                // effect in white mode and keeps downstream kelvin reads in
                // range. A reported value is clamped to the shared bounds.
                let reportedCT = (try? container.decode(Value<Int>.self, forKey: .ct))?.value ?? 0
                ct = Value(value: reportedCT == 0 ? 2700 : Self.clamp(reportedCT, 1200...6500))
                return
            }
            brightness = rawBrightness
            hue = rawHue
            sat = rawSat
            ct = try container.decode(Value<Int>.self, forKey: .ct)
            guard (0...100).contains(brightness.value), (0...360).contains(hue.value),
                  (0...100).contains(sat.value), (1200...6500).contains(ct.value) else {
                throw DecodingError.dataCorruptedError(forKey: .brightness, in: container,
                                                      debugDescription: "Invalid Nanoleaf state range")
            }
        }

        private static func clamp(_ value: Int, _ range: ClosedRange<Int>) -> Int {
            min(range.upperBound, max(range.lowerBound, value))
        }
    }
    struct Effects: Decodable {
        let select: String
        let effectsList: [String]
    }

    let name: String
    let serialNo: String
    let model: String
    let state: State
    let effects: Effects
    /// Descriptive only, so an odd value never fails the whole response.
    let firmwareVersion: String?
    let hardwareVersion: String?
    /// The arrangement, parsed strictly from the same response by
    /// `NanoleafTopologyParser`. A layout problem never costs the rest of
    /// the controller's state: power, colour and effects stay usable.
    var topology: Result<NanoleafArrangement, NanoleafTopologyProblem> = .failure(.notReported)

    private enum CodingKeys: String, CodingKey {
        case name, serialNo, model, state, effects, firmwareVersion, hardwareVersion
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        serialNo = try container.decode(String.self, forKey: .serialNo)
        model = try container.decode(String.self, forKey: .model)
        if decoder.userInfo[.nanoleafSingleEmitter] as? Bool == true {
            // The name is only a label, so a bulb that omits it still pairs
            // under a sensible default rather than failing as unreadable. The
            // state block itself stays required: a reading with no state is
            // genuinely unreadable, and defaulting it would misrepresent the
            // bulb. A bulb need not expose the panel effect list, so an absent
            // block decodes to an empty list, not a failure.
            if let reported = (try? container.decode(String.self, forKey: .name))?
                .trimmingCharacters(in: .whitespacesAndNewlines), !reported.isEmpty {
                name = reported
            } else {
                name = "Nanoleaf Essentials"
            }
            state = try container.decode(State.self, forKey: .state)
            effects = (try? container.decode(Effects.self, forKey: .effects))
                ?? Effects(select: "*Solid*", effectsList: [])
        } else {
            name = try container.decode(String.self, forKey: .name)
            state = try container.decode(State.self, forKey: .state)
            effects = try container.decode(Effects.self, forKey: .effects)
        }
        firmwareVersion = try? container.decodeIfPresent(String.self, forKey: .firmwareVersion)
        hardwareVersion = try? container.decodeIfPresent(String.self, forKey: .hardwareVersion)
    }

    /// Minimal header read before the full decode, to learn the product family
    /// from the reported `model` without the strict panel validation.
    private struct Identity: Decodable { let model: String }

    /// Decodes a controller reading from the local OpenAPI, choosing the
    /// decode path from the reported model: an Essentials bulb gets the
    /// tolerant single-emitter decode, every panel controller keeps the strict
    /// one. This is the pairing and refresh entry point; a direct
    /// `JSONDecoder().decode(NanoleafInfo.self, …)` stays strict (no family
    /// hint), which is what the protocol-level tests rely on.
    static func read(_ data: Data) throws -> NanoleafInfo {
        let family = (try? JSONDecoder().decode(Identity.self, from: data))
            .flatMap { NanoleafProductFamily(model: $0.model) }
        let decoder = JSONDecoder()
        decoder.userInfo[.nanoleafSingleEmitter] = (family == .essentials)
        return try decoder.decode(NanoleafInfo.self, from: data)
    }

    var isShapes: Bool { family == .shapes }
    /// Nil for any model LumenDesk does not drive panel by panel.
    var family: NanoleafProductFamily? { NanoleafProductFamily(model: model) }

    /// The raw selection, including the controller's reserved mode names
    /// (`*Static*`, `*Dynamic*`, `*Solid*`) that `appearance` leaves out.
    var selectedEffectName: String { effects.select }
    var appearance: NanoleafAppearance {
        NanoleafAppearance(colorMode: state.colorMode,
                           effect: state.colorMode == "effect" && effects.effectsList.contains(effects.select)
                                ? effects.select : nil)
    }
}

enum NanoleafError: LocalizedError, Equatable {
    case invalidAddress, pairingRequired, pairingWindowClosed, unsupportedModel
    case invalidResponse, unavailable, storageFailure, http(Int)
    case nameConflict, invalidName, streamUnavailable

    var errorDescription: String? {
        switch self {
        case .invalidAddress: return "Enter a device IP address or local hostname and a port from 1 to 65535."
        case .pairingRequired: return "Nanoleaf access expired. Pair this controller again."
        case .pairingWindowClosed: return "The light isn’t accepting new apps. Hold a controller’s power button for 5–7 seconds until its LED flashes, or for an Essentials bulb tap Connect to API in the Nanoleaf app, then pair within 30 seconds."
        case .unsupportedModel: return "This integration supports Nanoleaf Shapes (NL42), Aurora Light Panels (NL22), and Wi-Fi Essentials bulbs (NL75)."
        case .invalidResponse: return "The Nanoleaf controller returned an unreadable response."
        case .unavailable: return "Cannot reach the Nanoleaf controller. Check its power and your local network connection."
        case .storageFailure: return "Could not save Nanoleaf pairing in Keychain. Please try again."
        case .http(let code): return "The Nanoleaf controller rejected the request (HTTP \(code))."
        case .nameConflict: return "The controller already stores a scene with this name. Choose another name, or confirm replacing it."
        case .invalidName: return "Use a name of 1 to 64 characters. Names wrapped in asterisks are reserved by the controller."
        case .streamUnavailable: return "Live output needs the controller’s IPv4 address, and none was found. Pair using the controller’s IP address."
        }
    }
}

enum NanoleafProtocol {
    static let serviceType = "_nanoleafapi._tcp."
    /// What Aurora controllers on older firmware advertise instead. Home
    /// Assistant's Nanoleaf integration browses for both.
    static let legacyServiceType = "_nanoleafms._tcp."
    static let kelvinRange = 1200...6500

    static func color(hue: Double, saturation: Double, brightness: Double? = nil) -> [String: Any] {
        let hue = hue.isFinite ? hue - floor(hue) : 0
        var result: [String: Any] = [
            "hue": ["value": min(359, Int((hue * 360).rounded()))],
            "sat": ["value": percent(saturation)]
        ]
        if let brightness { result["brightness"] = ["value": percent(brightness)] }
        return result
    }

    static func percent(_ value: Double) -> Int {
        Int(((value.isFinite ? min(1, max(0, value)) : 0) * 100).rounded())
    }

    static func kelvin(_ value: Int) -> Int {
        min(kelvinRange.upperBound, max(kelvinRange.lowerBound, value))
    }
}
