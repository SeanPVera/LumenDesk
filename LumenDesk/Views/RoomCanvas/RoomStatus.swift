import SwiftUI

// MARK: - What a light's status is allowed to say
//
// Every state here is a claim about the light, so each one names the evidence
// it needs. "Confirmed" is only ever earned by a state reading from the light
// itself; not knowing, having merely sent something, and having no lights at
// all are states of their own.

enum RoomCanvasStatus: Int, CaseIterable, Equatable, Hashable {
    /// There is nothing to report on.
    case noLights
    /// The light has not reported its state yet, or the last command was
    /// cancelled and no reading has followed.
    case waiting
    /// A command is on its way and its reading has not come back.
    case pending
    /// Sent, and this light has no way to report that kind of change.
    case sent
    /// The light reported the state LumenDesk shows.
    case confirmed
    case changedElsewhere
    /// Not answering, or the last change failed.
    case needsAttention

    var title: String {
        switch self {
        case .noLights: return "No lights"
        case .waiting: return "Waiting for a reading"
        case .pending: return "Pending"
        case .sent: return "Sent, not confirmed"
        case .confirmed: return "Confirmed"
        case .changedElsewhere: return "Changed elsewhere"
        case .needsAttention: return "Needs attention"
        }
    }

    /// The words that follow a count: "2 confirmed".
    func phrase(count: Int) -> String {
        switch self {
        case .noLights: return "lights"
        case .waiting: return "waiting for a reading"
        case .pending: return "pending"
        case .sent: return "sent, not confirmed"
        case .confirmed: return "confirmed"
        case .changedElsewhere: return "changed elsewhere"
        case .needsAttention: return count == 1 ? "needs attention" : "need attention"
        }
    }

    var symbol: String {
        switch self {
        case .noLights: return "lightbulb.slash"
        case .waiting: return "ellipsis.circle"
        case .pending: return "clock.fill"
        case .sent: return "paperplane.fill"
        case .confirmed: return "checkmark.circle.fill"
        case .changedElsewhere: return "arrow.triangle.2.circlepath.circle.fill"
        case .needsAttention: return "exclamationmark.triangle.fill"
        }
    }

    var color: Color {
        switch self {
        case .noLights, .waiting: return Polar.meter
        case .pending: return Lumen.warn
        case .sent: return Polar.select
        case .confirmed: return Lumen.verdigris
        case .changedElsewhere: return Polar.changed
        case .needsAttention: return Lumen.fail
        }
    }

    /// Which state speaks for a group, most urgent first.
    static let bySeverity: [RoomCanvasStatus] = [
        .needsAttention, .pending, .changedElsewhere, .waiting, .sent, .confirmed
    ]

    @MainActor
    static func resolve(_ light: LightDevice, manager: LightManager) -> RoomCanvasStatus {
        let command = manager.commandState(for: light.id)
        // A slider waits a moment before it sends. The level on screen is
        // already the new one, so the last confirmation no longer covers it.
        if !light.isStale, manager.hasUnsentBrightness(light.id) { return .pending }
        if light.isStale || light.needsNanoleafPairing || command.phase == .failed { return .needsAttention }
        switch command.phase {
        case .queued, .sending, .applied: return .pending
        case .idle, .failed: break
        }
        if manager.externalChanges[light.id] != nil { return .changedElsewhere }
        switch command.lifecycle {
        case .sent: return .sent
        case .confirmed where manager.lastReportedState(for: light.id) != nil: return .confirmed
        default: return .waiting
        }
    }

    @MainActor
    static func resolve(_ lights: [LightDevice], manager: LightManager) -> RoomCanvasStatus {
        RoomStatusSummary(lights: lights, manager: manager).status
    }
}

/// The status of several lights, with the counts behind it, so a room where
/// three lights confirmed and one did not never reads as either.
struct RoomStatusSummary: Equatable {
    let counts: [RoomCanvasStatus: Int]
    /// Saved lights in the group, found or not.
    let total: Int
    /// Lights that have answered this session and still do.
    let responding: Int

    @MainActor
    init(lights: [LightDevice], missing: [MissingFixture] = [], manager: LightManager) {
        var counts: [RoomCanvasStatus: Int] = [:]
        for light in lights { counts[RoomCanvasStatus.resolve(light, manager: manager), default: 0] += 1 }
        for fixture in missing { counts[fixture.status, default: 0] += 1 }
        self.counts = counts
        total = lights.count + missing.count
        responding = lights.filter { !$0.isStale }.count
    }

    var status: RoomCanvasStatus {
        RoomCanvasStatus.bySeverity.first { counts[$0] != nil } ?? .noLights
    }

    /// "Confirmed", "All 4 confirmed", or "1 needs attention · 3 confirmed".
    var title: String {
        guard total > 0 else { return RoomCanvasStatus.noLights.title }
        let present = RoomCanvasStatus.bySeverity.compactMap { status in counts[status].map { (status, $0) } }
        if present.count == 1, let (status, count) = present.first {
            return total == 1 ? status.title : "All \(count) \(status.phrase(count: count))"
        }
        return present.map { "\($1) \($0.phrase(count: $1))" }.joined(separator: " \u{00B7} ")
    }

    /// "1 of 2 responding". Nil when every light answers.
    var respondingText: String? {
        responding == total ? nil : "\(responding) of \(total) responding"
    }
}

struct RoomCanvasStatusBadge: View {
    let status: RoomCanvasStatus
    /// Wording for a group; a single light uses the status's own title.
    var title: String? = nil
    var compact = false

    init(status: RoomCanvasStatus, title: String? = nil, compact: Bool = false) {
        self.status = status
        self.title = title
        self.compact = compact
    }

    init(summary: RoomStatusSummary, compact: Bool = false) {
        self.init(status: summary.status, title: summary.title, compact: compact)
    }

    var body: some View {
        let words = title ?? status.title
        Label(words, systemImage: status.symbol)
            .font(LumenType.body(size: compact ? 12 : 13, weight: .semibold))
            .foregroundStyle(status.color)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, compact ? 8 : 10)
            .padding(.vertical, compact ? 5 : 7)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(status.color.opacity(status == .changedElsewhere ? 0.08 : 0.11))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(status.color.opacity(0.42), lineWidth: 1)
            )
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Status: \(words)")
    }
}
