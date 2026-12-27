import Foundation

/// What LumenDesk remembers about a light between launches: enough to draw it
/// in its place, by name, before discovery finds it again. Never its state,
/// which only the light can report.
struct KnownFixture: Codable, Equatable {
    var name: String
    var brand: String?
    var sku: String?
    var lastSeen: Date?
}

/// A light saved in a room that has not been found since LumenDesk opened.
struct MissingFixture: Identifiable, Equatable {
    let id: String
    let name: String
    let lastSeen: Date?
    /// Whether discovery could still turn it up.
    let isStillLooking: Bool

    var status: RoomCanvasStatus { isStillLooking ? .waiting : .needsAttention }

    /// "Looking for it", "Not found · last seen 2 hours ago".
    func detail(now: Date = Date()) -> String {
        let seen = lastSeen.map { "last seen \(Self.elapsed(from: $0, to: now))" }
        return [isStillLooking ? "Looking for it" : "Not found", seen]
            .compactMap { $0 }.joined(separator: " \u{00B7} ")
    }

    static func elapsed(from date: Date, to now: Date) -> String {
        let seconds = max(0, now.timeIntervalSince(date))
        switch seconds {
        case ..<90: return "just now"
        case ..<5_400: return "\(Int((seconds / 60).rounded())) minutes ago"
        case ..<129_600: return "\(max(2, Int((seconds / 3_600).rounded()))) hours ago"
        default: return "\(max(2, Int((seconds / 86_400).rounded()))) days ago"
        }
    }

    /// Something to call a light saved before names were remembered.
    static func fallbackName(for id: String) -> String {
        let parts = id.split(separator: ":", maxSplits: 1).map(String.init)
        guard parts.count == 2, let brand = LightDevice.Brand(rawValue: parts[0]) else { return "Saved light" }
        let suffix = parts[1].filter { $0.isLetter || $0.isNumber }.suffix(6)
        return "\(brand.displayName) \(suffix)"
    }
}

extension Room {
    /// Where a light stands in the room: where it was dragged, or its default
    /// place. Counted over every saved light, so nothing moves as lights are
    /// found one by one.
    func anchor(for lightID: String) -> PlanAnchor {
        if let stored = fixtureAnchors[lightID] { return stored }
        guard let index = lightIDs.firstIndex(of: lightID) else { return PlanAnchor(x: 0.5, y: 0.5) }
        let defaults = PlanLayout.defaultAnchors(count: lightIDs.count)
        return defaults.indices.contains(index) ? defaults[index] : PlanAnchor(x: 0.5, y: 0.5)
    }
}
