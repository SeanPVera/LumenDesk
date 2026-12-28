import Foundation

/// What the last search for lights can honestly say. An empty result has
/// several unrelated causes, and each case here is claimed only on evidence
/// for it: silence alone is `nothingAnswered`, never "permission denied".
enum DiscoveryOutcome: Equatable {
    case notStarted
    case searching(phase: String)
    case found(responding: Int, known: Int)
    /// Only a Nanoleaf controller answered, and it has not been paired.
    case controllerNeedsPairing
    /// The system said the app may not use the local network.
    case permissionDenied
    case noNetwork
    /// Another app holds the port Govee lights reply on.
    case goveePortInUse
    case socketsUnavailable
    /// The system refused some or all of the search packets.
    case blocked(reason: String, everything: Bool)
    case nothingAnswered(interfaces: String)

    struct Evidence {
        var isScanning = false
        var scanPhase = ""
        var hasScanned = false
        var respondingLights = 0
        var knownLights = 0
        var hasUnpairedController = false
        var permissionDenied = false
        var lifxReady = true
        var goveeReady = true
        var interfaces: [String] = []
        var probes: [DiscoveryProbeReport] = []
    }

    static func resolve(_ evidence: Evidence) -> DiscoveryOutcome {
        if evidence.isScanning { return .searching(phase: evidence.scanPhase) }
        guard evidence.hasScanned else { return .notStarted }
        if evidence.respondingLights > 0 {
            return .found(responding: evidence.respondingLights, known: evidence.knownLights)
        }
        if evidence.permissionDenied { return .permissionDenied }
        if evidence.interfaces.isEmpty { return .noNetwork }
        if evidence.hasUnpairedController { return .controllerNeedsPairing }
        if !evidence.lifxReady && !evidence.goveeReady { return .socketsUnavailable }
        // An address with nobody at it is what most of a sweep finds, so it
        // is not a refusal. Only `datagramsFailed` is.
        if evidence.probes.contains(where: { $0.datagramsFailed > 0 }) {
            return .blocked(reason: evidence.probes.compactMap(\.lastError).first ?? "no reason given",
                            everything: evidence.probes.allSatisfy { !$0.reachedNetwork })
        }
        if !evidence.goveeReady { return .goveePortInUse }
        return .nothingAnswered(interfaces: evidence.interfaces.joined(separator: ", "))
    }

    var title: String {
        switch self {
        case .notStarted: return "Ready to look for lights"
        case .searching: return "Looking for lights"
        case .found(let responding, let known):
            return responding == known
                ? "\(responding) light\(responding == 1 ? "" : "s") answering"
                : "\(responding) of \(known) lights answering"
        case .controllerNeedsPairing: return "A Nanoleaf controller answered"
        case .permissionDenied: return "Local Network access is off"
        case .noNetwork: return "No network to search"
        case .goveePortInUse: return "Another app is using Govee\u{2019}s port"
        case .socketsUnavailable: return "The search couldn\u{2019}t start"
        case .blocked: return "The search was blocked"
        case .nothingAnswered: return "No lights answered"
        }
    }

    var detail: String {
        switch self {
        case .notStarted:
            return "LumenDesk asks lights on your local network to identify themselves."
        case .searching(let phase):
            return phase.isEmpty ? "This takes about five seconds." : "\(phase). This takes about five seconds."
        case .found:
            return "Choose the lights to add to a room."
        case .controllerNeedsPairing:
            return "Pair it below to control it. No other light answered."
        case .permissionDenied:
            return "The system told LumenDesk it may not reach devices on your local network. Turn on Local Network for LumenDesk in Settings, then try again."
        case .noNetwork:
            return "This device isn\u{2019}t on Wi\u{2011}Fi or Ethernet. Join the network your lights use, then try again."
        case .goveePortInUse:
            return "Govee lights reply on one fixed port, and something else on this device holds it. Quit other lighting apps, then try again. LIFX and Nanoleaf lights were still searched for, and none answered."
        case .socketsUnavailable:
            return "LumenDesk couldn\u{2019}t open the network connections it searches with. Quit other lighting apps, or restart LumenDesk, then try again."
        case .blocked(let reason, let everything):
            return "The system refused \(everything ? "every" : "some") search message\(everything ? "" : "s") (\(reason)). A VPN or a firewall that filters local traffic is the usual cause."
        case .nothingAnswered:
            return "The search went out and nothing replied. Check that the lights have power and use this same Wi\u{2011}Fi, that LAN Control is on for each Govee light in the Govee Home app, and that Local Network is allowed for LumenDesk. Silence doesn\u{2019}t say which of these it is."
        }
    }

    /// Whether the system's settings are somewhere worth sending the person.
    var suggestsSettings: Bool {
        switch self {
        case .permissionDenied, .nothingAnswered, .blocked: return true
        default: return false
        }
    }

    var isProblem: Bool {
        switch self {
        case .notStarted, .searching, .found, .controllerNeedsPairing: return false
        default: return true
        }
    }

    /// Whether coming back to the app is a reason to look again. The first
    /// search runs behind the permission prompt, so its packets can be gone
    /// before the person taps Allow; the same goes for fixing it in Settings
    /// or rejoining Wi-Fi.
    var isWorthRetryingOnReturn: Bool {
        switch self {
        case .permissionDenied, .noNetwork, .blocked, .nothingAnswered, .socketsUnavailable: return true
        default: return false
        }
    }
}
