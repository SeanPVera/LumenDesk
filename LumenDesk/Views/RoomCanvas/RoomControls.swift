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
    let editingOutput: Bool
    let listOnly: Bool
    let shortWindow: Bool
    let toggleOutput: () -> Void
    let toggleList: () -> Void
    @Environment(\.dynamicTypeSize) private var typeSize
    @StateObject private var output: RoomOutputState

    init(target: RoomTarget, targets: [LightDevice], title: String,
         openLight: @escaping (String) -> Void, targetWholeRoom: @escaping () -> Void,
         editingOutput: Bool, listOnly: Bool, shortWindow: Bool,
         toggleOutput: @escaping () -> Void, toggleList: @escaping () -> Void) {
        self.target = target
        self.targets = targets
        self.title = title
        self.openLight = openLight
        self.targetWholeRoom = targetWholeRoom
        self.editingOutput = editingOutput
        self.listOnly = listOnly
        self.shortWindow = shortWindow
        self.toggleOutput = toggleOutput
        self.toggleList = toggleList
        _output = StateObject(wrappedValue: RoomOutputState(lights: targets))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text(title)
                    .font(.polarDisplay(18, weight: .bold))
                    .foregroundStyle(Polar.chalk)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("room-dock-title")
                if target != .wholeRoom && !targets.isEmpty {
                    Button(action: targetWholeRoom) {
                        Image(systemName: "house")
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Polar.select)
                    .accessibilityLabel("Whole room")
                    .accessibilityIdentifier("room-dock-whole")
                }
                if targets.count == 1, let light = targets.first {
                    Button { openLight(light.id) } label: {
                        Image(systemName: "arrow.up.right.square")
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Polar.select)
                    .accessibilityLabel("Open \(light.label)\u{2019}s page")
                    .accessibilityIdentifier("room-dock-open")
                }
                if shortWindow && !targets.isEmpty {
                    Button(action: toggleOutput) {
                        Image(systemName: editingOutput ? "checkmark" : "paintpalette")
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("room-dock-controls")
                    .accessibilityLabel(editingOutput ? "Done" : "Color and white")
                }
                if !targets.isEmpty {
                    RoomPowerButtons(output: output, targets: targets, targetName: title)
                }
            }
            if targets.isEmpty {
                Button("Control the whole room", action: targetWholeRoom)
                    .buttonStyle(PolarButtonStyle(kind: .quiet))
            } else {
                RoomBrightnessSlider(output: output, targets: targets, targetName: title, large: true)
            }
            if !shortWindow && !targets.isEmpty {
                HStack(spacing: 8) {
                    Button(action: toggleOutput) {
                        Label(editingOutput ? "Done" : "Color & white",
                              systemImage: editingOutput ? "checkmark" : "paintpalette.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .accessibilityLabel(editingOutput ? "Done editing output" : "Color and white")
                    .accessibilityIdentifier("room-dock-controls")
                    if !typeSize.isAccessibilitySize {
                        Button(action: toggleList) {
                            Label(listOnly ? "Plan" : "Lights", systemImage: listOnly ? "square.grid.2x2" : "list.bullet")
                                .frame(maxWidth: .infinity)
                        }
                        .accessibilityIdentifier("room-dock-lights")
                    }
                }
                .buttonStyle(PolarButtonStyle(kind: .quiet, compact: true))
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: 26, style: .continuous)
                .fill(Polar.desk)
                .overlay(RoundedRectangle(cornerRadius: 26, style: .continuous)
                    .strokeBorder(Polar.rule, lineWidth: 1))
                .padding(.bottom, -30)
                .ignoresSafeArea(edges: .bottom)
        }
        .polarPinnedBar()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Controls for \(title)")
        .accessibilityIdentifier("room-dock")
    }
}

/// Mixed targets offer explicit actions. A unanimous target can be toggled
/// in one step, with both commands still available from the menu.
struct RoomPowerButtons: View {
    @EnvironmentObject private var manager: LightManager
    @ObservedObject var output: RoomOutputState
    let targets: [LightDevice]
    let targetName: String

    private var ids: Set<String> { Set(targets.map(\.id)) }
    private var onCount: Int { targets.filter(\.isOn).count }

    var body: some View {
        if onCount > 0 && onCount < targets.count {
            HStack(spacing: 6) {
                powerAction(true)
                powerAction(false)
            }
            .buttonStyle(PolarButtonStyle(kind: .quiet, compact: true))
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Mixed power, \(onCount) of \(targets.count) on")
        } else {
            let on = onCount > 0
            Button { manager.setPower(deviceIDs: ids, on: !on) } label: {
                Image(systemName: "power")
                    .font(.polarUI(18, weight: .semibold))
                    .foregroundStyle(on ? Polar.stage : Polar.chalk)
                    .frame(width: 44, height: 44)
                    .background(on ? Polar.chalk : Polar.raised, in: Circle())
                    .overlay(Circle().strokeBorder(Polar.meter.opacity(0.5), lineWidth: 1))
            }
            .buttonStyle(.plain)
            .contextMenu { powerAction(true); powerAction(false) }
            .accessibilityLabel("Turn \(on ? "off" : "on") \(targetName)")
            .accessibilityValue(on ? "On" : "Off")
            .accessibilityIdentifier(on ? "room-power-off" : "room-power-on")
        }
    }

    private func powerAction(_ on: Bool) -> some View {
        Button(on ? "On" : "Off") { manager.setPower(deviceIDs: ids, on: on) }
            .accessibilityLabel("Turn \(on ? "on" : "off") \(targetName)")
            .accessibilityIdentifier(on ? "room-power-on" : "room-power-off")
    }
}

/// A field is a local draft until Return. Losing focus (including changing
/// target) discards the draft without sending it.
#if os(macOS)
struct RoomValueField: View {
    let label: String
    let value: Int
    let range: ClosedRange<Int>
    let unit: String
    let submit: (Int) -> Void
    @FocusState private var focused: Bool
    @State private var draft = ""
    @State private var invalid = false

    var body: some View {
        HStack(spacing: 3) {
            TextField("", text: Binding(
                get: { focused ? draft : String(value) },
                set: { draft = $0; invalid = false }
            ))
            .textFieldStyle(.plain)
            .multilineTextAlignment(.trailing)
            .focused($focused)
            .frame(width: 42)
            .accessibilityLabel(label)
            .onChange(of: focused) { active in
                draft = active ? String(value) : ""
                invalid = false
            }
            .onSubmit {
                guard let entered = RoomValueInput.parse(draft, in: range) else {
                    invalid = true
                    return
                }
                focused = false
                submit(entered)
            }
            Text(unit).foregroundStyle(Polar.meter)
        }
        .font(.polarMono(12))
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(Polar.stage, in: RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6)
            .strokeBorder(invalid ? Polar.attention : focused ? Polar.select : Polar.rule, lineWidth: 1))
        .help("Enter \(range.lowerBound) to \(range.upperBound) \(unit) and press Return")
        .overlay(alignment: .bottomTrailing) {
            if invalid {
                Text("Use \(range.lowerBound)–\(range.upperBound) \(unit)")
                    .font(.polarUI(12)).foregroundStyle(Polar.attention)
                    .fixedSize().padding(4).background(Polar.stage).offset(y: 22)
            }
        }
        .zIndex(1)
    }
}
#endif

enum RoomValueInput {
    static func parse(_ text: String, in range: ClosedRange<Int>) -> Int? {
        let digits = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let number = Int(digits), range.contains(number) else { return nil }
        return number
    }
}

struct RoomBrightnessSlider: View {
    @EnvironmentObject private var manager: LightManager
    @ObservedObject var output: RoomOutputState
    let targets: [LightDevice]
    let targetName: String
    var large = false

    private var ids: Set<String> { Set(targets.map(\.id)) }
    private var level: Double { RoomOutputState.level(of: targets) }
    private var percentage: Int { Int((level * 100).rounded()) }
    private var mixed: Bool { RoomOutputState.hasMixedBrightness(targets) }
    private var tint: Color { targets.count == 1 ? (targets.first?.color ?? Polar.chalk) : Polar.select }
    private var valueLabel: String {
        mixed ? "Mixed \u{00B7} \(percentage)% average" : "\(percentage)%"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 6) {
                Text(mixed ? "Brightness · average" : "Brightness")
                    .font(.polarUI(14, weight: .medium))
                    .foregroundStyle(Polar.chalk)
                    .accessibilityHidden(true)
                Spacer(minLength: 0)
                #if os(macOS)
                RoomValueField(label: "Brightness of \(targetName) in percent",
                               value: percentage, range: 1...100, unit: "%") {
                    manager.setBrightness(deviceIDs: ids, value: Double($0) / 100)
                }
                #else
                Text("\(percentage)%")
                    .font(.polarDisplay(large ? 21 : 16, weight: .bold))
                    .monospacedDigit()
                    .accessibilityHidden(true)
                #endif
            }
            let brightness = Binding<Double>(
                get: { min(1, max(0.01, level)) },
                set: { manager.setBrightness(deviceIDs: ids, value: $0) }
            )
            #if os(macOS)
            LumenFader(label: "Brightness of \(targetName)", value: brightness,
                       range: 0.01...1, step: 0.01, track: .tint(tint),
                       format: { _ in valueLabel }, showsHeader: false)
                .accessibilityIdentifier("room-brightness")
            #else
            // Put semantics on the native control. Labelling a decorated
            // container makes the compact dimmer a generic accessibility
            // element instead of an adjustable slider.
            Slider(value: brightness, in: 0.01...1)
                .tint(tint)
                .accessibilityLabel("Brightness of \(targetName)")
                .accessibilityValue(valueLabel)
                .accessibilityIdentifier("room-brightness")
                .frame(minHeight: PolarTouch.minimum)
            #endif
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

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(AppPreferenceKey.subduedLighting) private var subdued = false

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
        .background(
            LinearGradient(colors: [Polar.violet.opacity(0.15), Polar.accent.opacity(0.08)],
                           startPoint: .leading, endPoint: .trailing),
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Polar.accent.opacity(0.6), lineWidth: 1))
        .accessibilityElement(children: .contain)
    }

    private var label: some View {
        VStack(alignment: .leading, spacing: 2) {
            Label("Live \u{00B7} \(response)", systemImage: "waveform")
                .font(.polarUI(13, weight: .semibold))
                .foregroundStyle(Polar.chalk)
            if controller.sourceStatus.isActiveCapture && !reduceMotion && !subdued {
                LiveBandMeter(controller: controller)
                    .frame(maxWidth: 240, minHeight: 22, maxHeight: 22)
            }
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

/// Use the existing input levels. Never start a second audio session for a meter.
struct LiveBandMeter: View {
    @ObservedObject var controller: AudioReactiveSessionController

    var body: some View {
        let input = controller.latestSnapshot
        let bands = [input.bass, input.mids, input.highs]
        return Canvas { context, size in
            let step = size.width / 36
            for i in 0..<36 {
                let level = CGFloat(min(1, max(0, bands[i / 12])))
                let height = max(2, size.height * level)
                let rect = CGRect(x: CGFloat(i) * step, y: (size.height - height) / 2,
                                  width: max(1, step * 0.62), height: height)
                let color = [Polar.coral, Polar.violet, Polar.select][i / 12]
                context.fill(Path(roundedRect: rect, cornerRadius: 1.5), with: .color(color))
            }
        }
        .accessibilityHidden(true)
    }
}

// MARK: - Saved Looks

/// The only place a saved Look can reach beyond the current room selection.
/// Nothing is sent until one of the named choices is pressed.
struct SavedLookReview: View {
    @EnvironmentObject private var manager: LightManager
    @Environment(\.dismiss) private var dismiss
    let plan: SavedLookPlan
    let apply: (SavedLookPlan.Choice) -> Void

    private func name(_ id: String) -> String {
        manager.devices.first { $0.id == id }?.label ?? "Unavailable light"
    }

    private var selectedTitle: String {
        if plan.overlap.count == 1, let id = plan.overlap.first { return "Apply to \(name(id)) only" }
        return "Apply to \(plan.overlap.count) selected lights only"
    }

    private var savedTitle: String {
        let count = plan.saved.count
        let lights = count == 1 ? name(plan.saved[0]) : "\(count) lights"
        return plan.changesRoom ? "Open \(plan.roomName) and apply to \(lights)" : "Apply to \(lights)"
    }

    private func choose(_ choice: SavedLookPlan.Choice) {
        dismiss()
        apply(choice)
    }

    var body: some View {
        VStack(spacing: 0) {
            PolarSheetHeader(title: plan.look.name, detail: "Saved lights in \(plan.roomName)", doneTitle: "Cancel") {
                dismiss()
            }
            ScrollView {
                VStack(alignment: .leading, spacing: PolarSpacing.md) {
                    if plan.changesRoom {
                        Text("This Look is in another room. Applying it will switch rooms.")
                    } else if plan.overlap.isEmpty {
                        Text("None of the selected lights are in this Look.")
                    } else if plan.saved != plan.overlap {
                        Text("Choose the checked lights or use all the lights listed here.")
                    }
                    ForEach(plan.saved, id: \.self) { id in
                        if let state = plan.look.snapshots[id] {
                            HStack(spacing: 10) {
                                Image(systemName: plan.overlap.contains(id) ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(plan.overlap.contains(id) ? Polar.select : Polar.meter)
                                    .accessibilityLabel(plan.overlap.contains(id) ? "Selected" : "Outside selection")
                                Circle().fill(Color(hue: state.hue, saturation: state.saturation, brightness: 1))
                                    .frame(width: 16, height: 16).accessibilityHidden(true)
                                Text(name(id)).fixedSize(horizontal: false, vertical: true)
                                Spacer()
                                Text(state.isOn ? "\(Int((state.brightness * 100).rounded()))%" : "Off")
                                    .font(.polarMono(13))
                            }
                            .accessibilityElement(children: .combine)
                        }
                    }
                    if plan.omittedCount > 0 {
                        Text("\(plan.omittedCount) saved outside this room or unavailable. They will stay unchanged.")
                            .foregroundStyle(Polar.meter)
                    }
                    if !plan.overlap.isEmpty && plan.overlap != plan.saved {
                        Button { choose(.selected) } label: {
                            Text(selectedTitle).frame(maxWidth: .infinity)
                        }
                        .buttonStyle(PolarButtonStyle(kind: .prominent))
                        .accessibilityIdentifier("look-apply-selected")
                    }
                    Button { choose(.saved) } label: {
                        Text(savedTitle).frame(maxWidth: .infinity)
                    }
                    .buttonStyle(PolarButtonStyle(kind: plan.overlap == plan.saved ? .prominent : .quiet))
                    .accessibilityIdentifier("look-apply-saved")
                }
                .font(.polarUI(15))
                .padding(PolarSpacing.lg)
            }
        }
        .foregroundStyle(Polar.chalk)
        .background(Polar.stage)
        .sheetFrame(minWidth: 410, idealWidth: 490, minHeight: 380, idealHeight: 510)
        .managedActionConfirmations(manager)
    }
}

// MARK: - Preview on the shelf

/// A theme being tried on from the Look shelf, with both ways out of it. It
/// reports what the lights did, not what they were asked to do.
struct LookPreviewBar: View {
    @EnvironmentObject private var manager: LightManager
    let owner: LookPreviewOwner
    @State private var comparing = false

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
                    Button("Compare") { comparing = true }
                        .buttonStyle(PolarButtonStyle(kind: .quiet, compact: true))
                        .accessibilityIdentifier("preview-compare")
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
            .sheet(isPresented: $comparing) {
                VStack(spacing: 0) {
                    PolarSheetHeader(title: preview.name, detail: report.summary) { comparing = false }
                    ScrollView {
                        VStack(spacing: 12) {
                            ForEach(manager.rehearsalSnapshot, id: \.deviceID) { before in
                                if manager.lookPreview?.id == preview.id,
                                   let light = manager.devices.first(where: { $0.id == before.deviceID }) {
                                    PreviewComparisonRow(light: light, before: before)
                                }
                            }
                            if let summary = manager.lastActionSummary, summary.hasPrefix("Previewing") {
                                Text(summary).font(.polarUI(12)).foregroundStyle(Polar.meter)
                            }
                        }
                        .padding(PolarSpacing.md)
                    }
                }
                .foregroundStyle(Polar.chalk)
                .background(Polar.stage)
                .sheetFrame(minWidth: 420, idealWidth: 520, minHeight: 350, idealHeight: 460)
            }
            .background(Polar.mint.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Polar.mint.opacity(0.45), lineWidth: 1))
        }
    }
}

private struct PreviewComparisonRow: View {
    @EnvironmentObject private var manager: LightManager
    @ObservedObject var light: LightDevice
    let before: LightRuntimeSnapshot

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(light.label).font(.polarUI(15, weight: .semibold))
            sample("Before", on: before.isOn, level: before.brightness, color: before.color)
            sample("Preview", on: light.isOn, level: light.brightness, color: light.color)
            Text(RoomCanvasStatus.resolve(light, manager: manager).title)
                .font(.polarUI(12)).foregroundStyle(Polar.meter)
        }
        .polarPanel(fill: Polar.desk, radius: Polar.radiusCard, padding: 12)
        .accessibilityElement(children: .combine)
    }

    private func sample(_ name: String, on: Bool, level: Double, color: Color) -> some View {
        HStack {
            Text(name).font(.polarUI(13))
            Spacer()
            Circle().fill(color).frame(width: 16, height: 16)
            Text(LightManager.hexString(color)).font(.polarMono(12))
            Text(on ? "\(Int((level * 100).rounded()))%" : "Off").font(.polarMono(13))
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
    var limit: Int = 3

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
                        ForEach(troubled.prefix(limit)) { light in LightTroubleLine(light: light) }
                        if troubled.count > limit {
                            Text("And \(troubled.count - limit) more.").font(.polarUI(12)).foregroundStyle(Polar.meter)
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
            let single = retryable.count == 1 ? troubled.first(where: { retryable.contains($0.id) }) : nil
            Button(single.map { "Retry \($0.label) only" } ?? "Retry failed changes (\(retryable.count))") {
                manager.retryFailedChanges(deviceIDs: retryable)
            }
            .buttonStyle(PolarButtonStyle(kind: .prominent, compact: true))
            .accessibilityHint("Sends the change again, only to the lights it failed on")
            .accessibilityIdentifier(single.map { "retry-\($0.label)" } ?? "retry-failed-lights")
        }
        Button("Check connection") { troubled.forEach { manager.checkConnection($0) } }
            .buttonStyle(PolarButtonStyle(kind: .quiet, compact: true))
            .accessibilityHint("Asks the lights to answer. Sends no change.")
            .accessibilityIdentifier("check-troubled-lights")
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

    private var requested: String? {
        guard let expected = manager.commandCoordinator.state.failedExpectations[light.id] else { return nil }
        var parts = [String]()
        if let power = expected.isOn { parts.append(power ? "On" : "Off") }
        if let level = expected.brightness { parts.append("\(Int((level * 100).rounded()))%") }
        if let kelvin = expected.kelvin { parts.append(LightTemperature.label(kelvin)) }
        if expected.color != nil { parts.append("color change") }
        return parts.isEmpty ? nil : "Requested " + parts.joined(separator: " · ")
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
            if let requested {
                Text(requested).font(.polarUI(12, weight: .medium)).foregroundStyle(Polar.chalk)
            }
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
    let selectChanged: (Set<String>) -> Void

    private var currentRoom: Room { manager.rooms.first { $0.id == room.id } ?? room }

    var body: some View {
        let lights = manager.devices(in: currentRoom)
        let missing = manager.missingFixtures(in: currentRoom)
        let summary = RoomStatusSummary(lights: lights, missing: missing, manager: manager)
        let retryable = manager.retryableDeviceIDs(in: Set(lights.map(\.id)))
        let changed = Set(lights.map(\.id).filter { manager.externalChanges[$0] != nil })
        VStack(spacing: 0) {
            PolarSheetHeader(title: "\(currentRoom.name) status", detail: summary.respondingText ?? summary.title) { dismiss() }
            ScrollView {
                VStack(alignment: .leading, spacing: PolarSpacing.md) {
                    if !changed.isEmpty {
                        ExternalChangeNotice(deviceIDs: changed, limit: .max)
                        Button("Select changed lights") {
                            selectChanged(changed)
                            dismiss()
                        }
                        .buttonStyle(PolarButtonStyle(kind: .quiet))
                        .accessibilityHint("Aims room controls at just the lights changed elsewhere")
                    }
                    NeedsAttentionStrip(lights: lights, openSetup: openSetup, limit: .max)
                    if summary.status == .needsAttention {
                        Text("Check connection asks for a fresh reading without changing the lights. Retry sends the original request again.")
                            .font(.polarUI(13)).foregroundStyle(Polar.meter)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(lights) { light in
                            statusRow(name: light.label, status: RoomCanvasStatus.resolve(light, manager: manager), detail: nil)
                            if retryable.count > 1 && retryable.contains(light.id) {
                                Button("Retry \(light.label) only") {
                                    manager.retryFailedChanges(deviceIDs: [light.id])
                                }
                                .buttonStyle(PolarButtonStyle(kind: .quiet, compact: true))
                                .accessibilityIdentifier("retry-\(light.label)")
                            }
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
