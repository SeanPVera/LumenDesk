import SwiftUI

// MARK: - Pinned room controls

/// The compact room's name, power and brightness, pinned under the page so
/// they are in reach however long the list of lights is. Everything here acts
/// on the target named in it and on nothing else.
struct RoomControlDock: View {
    @EnvironmentObject private var manager: LightManager
    let target: RoomTarget
    let targets: [LightDevice]
    let title: String
    let openLight: (String) -> Void
    let targetWholeRoom: () -> Void
    @StateObject private var output: RoomOutputState

    init(target: RoomTarget, targets: [LightDevice], title: String,
         openLight: @escaping (String) -> Void, targetWholeRoom: @escaping () -> Void) {
        self.target = target
        self.targets = targets
        self.title = title
        self.openLight = openLight
        self.targetWholeRoom = targetWholeRoom
        _output = StateObject(wrappedValue: RoomOutputState(lights: targets))
    }

    private var ids: Set<String> { Set(targets.map(\.id)) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: PolarSpacing.sm) {
                    heading
                    Spacer(minLength: 8)
                    if !targets.isEmpty { power }
                }
                VStack(alignment: .leading, spacing: 8) {
                    heading
                    if !targets.isEmpty { power }
                }
            }
            if targets.isEmpty {
                Button("Control the whole room", action: targetWholeRoom)
                    .buttonStyle(PolarButtonStyle(kind: .quiet))
            } else {
                RoomBrightnessSlider(targets: targets, targetName: title)
            }
        }
        .padding(.horizontal, PolarSpacing.md)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Polar.desk)
        .overlay(alignment: .top) { Rectangle().fill(Polar.rule).frame(height: 1) }
        .polarPinnedBar()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Controls for \(title)")
        .accessibilityIdentifier("room-dock")
    }

    private var heading: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.polarDisplay(16, weight: .semibold))
                    .foregroundStyle(Polar.chalk)
                    .lineLimit(2)
                    .accessibilityIdentifier("room-dock-title")
                Text(targets.isEmpty ? "Tap a light, or take the whole room" : RoomStatusSummary(lights: targets, manager: manager).title)
                    .font(.polarUI(12))
                    .foregroundStyle(Polar.meter)
                    .lineLimit(2)
            }
            if targets.count == 1, let light = targets.first {
                Button { openLight(light.id) } label: {
                    Label("Open", systemImage: "chevron.right.circle")
                }
                .buttonStyle(PolarButtonStyle(kind: .quiet, compact: true))
                .accessibilityLabel("Open \(light.label)\u{2019}s page")
                .accessibilityIdentifier("room-dock-open")
            }
        }
    }

    private var power: some View {
        RoomPowerButtons(targets: targets, targetName: title)
    }
}

/// On and Off for a named target. Each button says who it changes.
struct RoomPowerButtons: View {
    @EnvironmentObject private var manager: LightManager
    let targets: [LightDevice]
    let targetName: String

    private var ids: Set<String> { Set(targets.map(\.id)) }
    private var onCount: Int { targets.filter(\.isOn).count }
    private var countNote: String { targets.count > 1 ? " \(targets.count)" : "" }

    var body: some View {
        PolarToolRow(spacing: 8) {
            Button("On\(countNote)") { manager.setPower(deviceIDs: ids, on: true) }
                .buttonStyle(PolarButtonStyle(kind: onCount == targets.count ? .prominent : .quiet))
                .accessibilityLabel("Turn on \(targetName)")
                .accessibilityAddTraits(onCount == targets.count ? .isSelected : [])
                .accessibilityIdentifier("room-power-on")
            Button("Off\(countNote)") { manager.setPower(deviceIDs: ids, on: false) }
                .buttonStyle(PolarButtonStyle(kind: onCount == 0 ? .selected : .quiet))
                .accessibilityLabel("Turn off \(targetName)")
                .accessibilityAddTraits(onCount == 0 ? .isSelected : [])
                .accessibilityIdentifier("room-power-off")
        }
    }
}

struct RoomBrightnessSlider: View {
    @EnvironmentObject private var manager: LightManager
    let targets: [LightDevice]
    let targetName: String

    private var ids: Set<String> { Set(targets.map(\.id)) }
    private var level: Double { RoomOutputState.level(of: targets) }
    private var valueLabel: String {
        let value = "\(Int((level * 100).rounded()))%"
        return RoomOutputState.hasMixedBrightness(targets) ? "Mixed \u{00B7} \(value) average" : value
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Brightness").font(.polarUI(13, weight: .semibold))
                Spacer()
                Text(valueLabel).font(.polarMono(12)).foregroundStyle(Polar.meter)
            }
            .accessibilityHidden(true)
            Slider(value: Binding(
                get: { level },
                set: { manager.setBrightness(deviceIDs: ids, value: $0) }
            ), in: 0.01...1)
            .tint(Polar.accent)
            .frame(minHeight: 44)
            .accessibilityLabel("Brightness of \(targetName)")
            .accessibilityValue(valueLabel)
            .accessibilityIdentifier("room-brightness")
        }
    }
}

// MARK: - Live indicator

/// Says a show is running in this room, what it is listening to, and stops it.
/// It stays on the room for as long as the show runs, whether or not the Live
/// sheet is open.
struct RoomLiveBar: View {
    @EnvironmentObject private var manager: LightManager
    let room: Room
    let openControls: () -> Void

    var body: some View {
        if let show = manager.liveShow(for: .room(room.id)) {
            RoomLiveBarContent(controller: manager.musicModeController, show: show,
                               response: manager.musicPreset(for: show.scope).displayName,
                               openControls: openControls,
                               stop: { manager.stopEffect(scope: show.scope, restore: true) })
        } else if manager.suspendedLiveShows.contains(where: { $0.scope == .room(room.id) }),
                  let message = manager.suspendedLiveMessage {
            VStack(alignment: .leading, spacing: 10) {
                Label(message, systemImage: "pause.circle.fill")
                    .font(.polarUI(13, weight: .semibold))
                    .foregroundStyle(Polar.chalk)
                    .fixedSize(horizontal: false, vertical: true)
                PolarToolRow(spacing: 8) {
                    Button("Resume on \(manager.suspendedLiveShows.first?.sourceName ?? "the same source")") {
                        manager.resumeSuspendedLiveShows()
                    }
                    .buttonStyle(PolarButtonStyle(kind: .prominent, compact: true))
                    Button("Leave it off") { manager.dismissSuspendedLiveShows() }
                        .buttonStyle(PolarButtonStyle(kind: .quiet, compact: true))
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Polar.pending.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Polar.pending.opacity(0.45), lineWidth: 1))
        }
    }
}

private struct RoomLiveBarContent: View {
    @ObservedObject var controller: AudioReactiveSessionController
    let show: LiveShow
    let response: String
    let openControls: () -> Void
    let stop: () -> Void

    private var sourceLine: String {
        controller.sourceStatus.isActiveCapture
            ? show.sourceName
            : "\(show.sourceName) \u{00B7} \(controller.sourceStatus.displayName)"
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: PolarSpacing.sm) { label; Spacer(minLength: 8); buttons }
            VStack(alignment: .leading, spacing: 8) { label; buttons }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Polar.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Polar.accent.opacity(0.6), lineWidth: 1))
        .accessibilityElement(children: .contain)
    }

    private var label: some View {
        VStack(alignment: .leading, spacing: 2) {
            Label("Live \u{00B7} \(response)", systemImage: "waveform")
                .font(.polarUI(13, weight: .semibold))
                .foregroundStyle(Polar.chalk)
            Text("Listening to \(sourceLine)")
                .font(.polarUI(12))
                .foregroundStyle(Polar.meter)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Live is running. \(response), listening to \(sourceLine).")
        .accessibilityIdentifier("room-live-indicator")
    }

    private var buttons: some View {
        PolarToolRow(spacing: 8) {
            Button("Controls", action: openControls)
                .buttonStyle(PolarButtonStyle(kind: .quiet, compact: true))
                .accessibilityLabel("Live controls")
            Button("Stop and restore", action: stop)
                .buttonStyle(PolarButtonStyle(kind: .danger, compact: true))
                .accessibilityHint("Stops Live and puts the lights back to how they were")
        }
    }
}

// MARK: - Preview on the shelf

/// A theme being tried on from the Look shelf, with both ways out of it. It
/// reports what the lights did, not what they were asked to do.
struct LookPreviewBar: View {
    @EnvironmentObject private var manager: LightManager
    let owner: LookPreviewOwner

    var body: some View {
        if let preview = manager.lookPreview, preview.owner == owner, let report = manager.previewReport() {
            VStack(alignment: .leading, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Label("Previewing \u{201C}\(preview.name)\u{201D}", systemImage: "eye")
                        .font(.polarUI(13, weight: .semibold))
                        .foregroundStyle(Polar.chalk)
                    Text(report.summary)
                        .font(.polarUI(12))
                        .foregroundStyle(Polar.meter)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
                PolarToolRow(spacing: 8) {
                    Button("Keep") { manager.endPreview(ownedBy: owner, restore: false) }
                        .buttonStyle(PolarButtonStyle(kind: .prominent, compact: true))
                        .accessibilityLabel("Keep \(preview.name)")
                        .accessibilityHint("Leaves the lights as they are. Undo goes back.")
                    Button("Restore") { manager.endPreview(ownedBy: owner, restore: true) }
                        .buttonStyle(PolarButtonStyle(kind: .quiet, compact: true))
                        .accessibilityLabel("Restore the lights from before \(preview.name)")
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Polar.mint.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Polar.mint.opacity(0.45), lineWidth: 1))
        }
    }
}

// MARK: - Recovery

/// Lights in a room that need something, with the action that helps each one.
/// Asking whether a light is there and sending a failed change again are
/// different things, so they are different buttons.
struct NeedsAttentionStrip: View {
    @EnvironmentObject private var manager: LightManager
    let lights: [LightDevice]
    /// Where a controller is paired again. Nil where that is not on offer.
    let openSetup: (() -> Void)?

    private var troubled: [LightDevice] {
        lights.filter { RoomCanvasStatus.resolve($0, manager: manager) == .needsAttention }
    }

    var body: some View {
        let troubled = troubled
        if !troubled.isEmpty {
            let retryable = manager.retryableDeviceIDs(in: Set(troubled.map(\.id)))
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: RoomCanvasStatus.needsAttention.symbol)
                        .foregroundStyle(Polar.attention)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(troubled.prefix(3)) { light in LightTroubleLine(light: light) }
                        if troubled.count > 3 {
                            Text("And \(troubled.count - 3) more.").font(.polarUI(12)).foregroundStyle(Polar.meter)
                        }
                    }
                }
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { actions(troubled, retryable: retryable) }
                    VStack(alignment: .leading, spacing: 8) { actions(troubled, retryable: retryable) }
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Polar.attention.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Polar.attention.opacity(0.45), lineWidth: 1))
            .accessibilityElement(children: .contain)
        }
    }

    @ViewBuilder
    private func actions(_ troubled: [LightDevice], retryable: Set<String>) -> some View {
        if !retryable.isEmpty {
            Button("Retry failed change\(retryable.count == 1 ? "" : "s") (\(retryable.count))") {
                manager.retryFailedChanges(deviceIDs: retryable)
            }
            .buttonStyle(PolarButtonStyle(kind: .prominent, compact: true))
            .accessibilityHint("Sends the change again, only to the lights it failed on")
        }
        Button("Check connection") { troubled.forEach { manager.checkConnection($0) } }
            .buttonStyle(PolarButtonStyle(kind: .quiet, compact: true))
            .accessibilityHint("Asks the lights to answer. Sends no change.")
        if let openSetup, troubled.contains(where: \.needsNanoleafPairing) {
            Button("Pair again", action: openSetup)
                .buttonStyle(PolarButtonStyle(kind: .quiet, compact: true))
        }
    }
}

/// What is wrong with one light: what it was asked for, and what it last said.
struct LightTroubleLine: View {
    @EnvironmentObject private var manager: LightManager
    @ObservedObject var light: LightDevice

    private var problem: String {
        if light.needsNanoleafPairing { return "needs pairing again" }
        let command = manager.commandState(for: light.id)
        if light.isStale { return command.phase == .failed ? "isn\u{2019}t answering; the last change didn\u{2019}t reach it" : "isn\u{2019}t answering" }
        return "is answering, but the last change isn\u{2019}t on it"
    }

    private var lastReported: String {
        guard let state = manager.lastReportedState(for: light.id) else { return "It hasn\u{2019}t reported its state this session." }
        let level = "\(Int((state.brightness * 100).rounded()))%"
        return "Last reported \(state.isOn ? "on at \(level)" : "off"), \(state.confirmedAt.formatted(date: .omitted, time: .shortened))."
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text("\(light.label) \(problem)")
                .font(.polarUI(13, weight: .semibold))
                .foregroundStyle(Polar.chalk)
            Text(lastReported)
                .font(.polarUI(12))
                .foregroundStyle(Polar.meter)
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }
}

/// Every light in the room has stopped answering, which on a LAN-only app
/// points at the network rather than at one light.
struct OfflineBanner: View {
    @EnvironmentObject private var manager: LightManager
    let room: Room

    /// Only this room's lights. Another room's failed change is not this
    /// room's to send again.
    static func retryable(in room: Room, manager: LightManager) -> Set<String> {
        manager.retryableDeviceIDs(in: Set(room.lightIDs))
    }

    var body: some View {
        let retryable = Self.retryable(in: room, manager: manager)
        VStack(alignment: .leading, spacing: 10) {
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text("No light in \(room.name) is answering")
                        .font(.polarUI(13, weight: .semibold))
                    Text("What you see is what they last reported. Changes are still sent, and show as failed if nothing answers.")
                        .font(.polarUI(12))
                        .foregroundStyle(Polar.meter)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } icon: {
                Image(systemName: "wifi.exclamationmark").foregroundStyle(Polar.pending)
            }
            PolarToolRow(spacing: 8) {
                Button("Check connection") { manager.findLights() }
                    .buttonStyle(PolarButtonStyle(kind: .prominent, compact: true))
                    .disabled(manager.isScanning)
                if !retryable.isEmpty {
                    Button("Retry failed changes (\(retryable.count))") { manager.retryFailedChanges(deviceIDs: retryable) }
                        .buttonStyle(PolarButtonStyle(kind: .quiet, compact: true))
                }
            }
        }
        .padding(PolarSpacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Polar.desk, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
            .stroke(Polar.pending.opacity(0.6), lineWidth: 1))
    }
}

// MARK: - Room status

/// Where the room's status leads: each light that needs an answer, what it
/// showed before and after, and both things that can be done about it.
struct RoomStatusView: View {
    @EnvironmentObject private var manager: LightManager
    @Environment(\.dismiss) private var dismiss
    let room: Room
    let openSetup: () -> Void

    private var currentRoom: Room { manager.rooms.first { $0.id == room.id } ?? room }

    var body: some View {
        let lights = manager.devices(in: currentRoom)
        let missing = manager.missingFixtures(in: currentRoom)
        let summary = RoomStatusSummary(lights: lights, missing: missing, manager: manager)
        let changed = Set(lights.map(\.id).filter { manager.externalChanges[$0] != nil })
        VStack(spacing: 0) {
            PolarSheetHeader(title: "\(currentRoom.name) status", detail: summary.respondingText ?? summary.title) { dismiss() }
            ScrollView {
                VStack(alignment: .leading, spacing: PolarSpacing.md) {
                    if !changed.isEmpty { ExternalChangeNotice(deviceIDs: changed, limit: .max) }
                    NeedsAttentionStrip(lights: lights, openSetup: openSetup)
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(lights) { light in
                            statusRow(name: light.label, status: RoomCanvasStatus.resolve(light, manager: manager), detail: nil)
                        }
                        ForEach(missing) { fixture in
                            statusRow(name: fixture.name, status: fixture.status, detail: fixture.detail())
                        }
                    }
                    .polarPanel(fill: Polar.desk, radius: Polar.radiusCard, padding: 12)
                }
                .padding(PolarSpacing.md)
            }
        }
        .background(Polar.stage)
        .foregroundStyle(Polar.chalk)
        .sheetFrame(minWidth: 460, idealWidth: 520, minHeight: 420, idealHeight: 560)
        .managedActionConfirmations(manager)
    }

    private func statusRow(name: String, status: RoomCanvasStatus, detail: String?) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: status.symbol).foregroundStyle(status.color).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(name).font(.polarUI(14, weight: .semibold))
                Text(detail ?? status.title).font(.polarUI(12)).foregroundStyle(Polar.meter)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 8)
        .frame(minHeight: 44)
        .accessibilityElement(children: .combine)
    }
}

/// A sheet's title and Done, with Done always in the same reachable place.
struct PolarSheetHeader: View {
    let title: String
    var detail: String? = nil
    var doneTitle: String = "Done"
    let done: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: PolarSpacing.sm) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.polarDisplay(20, weight: .bold))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                if let detail {
                    Text(detail)
                        .font(.polarUI(13))
                        .foregroundStyle(Polar.meter)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            Button(doneTitle, action: done)
                .buttonStyle(PolarButtonStyle(kind: .quiet))
                .keyboardShortcut(.cancelAction)
                .layoutPriority(1)
        }
        .padding(PolarSpacing.md)
        .background(Polar.desk)
        .overlay(alignment: .bottom) { Rectangle().fill(Polar.ruleSoft).frame(height: 1) }
        .polarPinnedBar()
    }
}
