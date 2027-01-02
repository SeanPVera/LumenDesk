import SwiftUI
import Foundation
import UniformTypeIdentifiers

private enum RoomLiveResponse: String, CaseIterable, Identifiable {
    case calm = "Calm"
    case pulse = "Pulse"
    case spatial = "Spatial"
    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .calm: return "water.waves"
        case .pulse: return "waveform.path.ecg"
        case .spatial: return "arrow.left.and.right"
        }
    }

    var summary: String {
        switch self {
        case .calm: return "Restrained level and slow palette movement."
        case .pulse: return "Brightness follows the beat without flashes."
        case .spatial: return "Color travels through room order and addressable surfaces."
        }
    }

    var preset: MusicModePreset {
        switch self {
        case .calm: return .ambient
        case .pulse: return .balanced
        case .spatial: return .cinematic
        }
    }
}

/// Live for one room: what it listens to, how the lights respond, and whether
/// it is running. The response belongs to this room; another room's show keeps
/// its own. Rooms share one source, and this says so when it matters.
struct RoomLiveView: View {
    @EnvironmentObject private var manager: LightManager
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let room: Room
    @State private var source: LiveGuidance.Source = .platform
    @State private var audioFile: URL? = nil
    @State private var fileProblem: String? = nil
    @State private var choosingFile: Bool = false
    @State private var confirmingLocalAudio: Bool = false
    @State private var showingStudioControls: Bool = false
    @AppStorage(AppPreferenceKey.audioPrivacyAcknowledged) private var audioAcknowledged = false

    private var scope: LightScope { .room(room.id) }
    private var show: LiveShow? { manager.liveShow(for: scope) }
    private var isRunning: Bool { show != nil }
    private var roomLights: [LightDevice] { manager.devices(in: room) }
    private var topology: FixtureTopology { manager.fixtureTopology(for: scope) }
    private var preset: MusicModePreset { manager.musicPreset(for: scope) }
    /// The chosen source, or nil while a file is still to be picked.
    private var capture: MusicCapturePreference? {
        switch source {
        case .platform: return .platformDefault
        case .file: return audioFile.map { .file($0) }
        case .midiClock: return .midiClock
        }
    }
    private var conflict: String? { isRunning ? nil : capture.flatMap { manager.liveSourceConflict($0, for: scope) } }
    private var failure: LiveStartFailure? { manager.liveFailure.flatMap { $0.scope == scope ? $0 : nil } }

    var body: some View {
        VStack(spacing: 0) {
            PolarSheetHeader(title: "Live \u{2014} \(room.name)",
                             detail: show.map { "Running on \($0.sourceName)" } ?? "Not running",
                             doneTitle: isRunning ? "Keep running" : "Done") { dismiss() }
            GeometryReader { geometry in
                if geometry.size.width >= 760 {
                    HStack(spacing: 0) {
                        stage.padding(12)
                        Rectangle().fill(Polar.ruleSoft).frame(width: 1)
                        ScrollView { controls }
                            .frame(width: 320)
                            .background(Polar.deck)
                    }
                } else {
                    ScrollView {
                        VStack(spacing: 0) {
                            if isRunning { stage.frame(height: 210).padding(12) }
                            controls
                            if !isRunning { stage.frame(height: 240).padding(12) }
                        }
                    }
                }
            }
            actionBar
        }
        .background(Polar.stage)
        .font(.polarUI(13))
        .foregroundStyle(Polar.chalk)
        .sheetFrame(minWidth: 620, idealWidth: 960, minHeight: 560, idealHeight: 640)
        .onAppear(perform: showWhatIsRunning)
        .onDisappear { if failure != nil { manager.liveFailure = nil } }
        .fileImporter(isPresented: $choosingFile, allowedContentTypes: [.audio]) { result in
            switch result {
            case .success(let url):
                audioFile = url
                fileProblem = nil
            case .failure(let error):
                fileProblem = "That file couldn\u{2019}t be opened: \(error.localizedDescription) Choose another one."
            }
        }
        .alert("Local audio analysis", isPresented: $confirmingLocalAudio) {
            Button("Cancel", role: .cancel) {}
            Button("Continue") {
                audioAcknowledged = true
                start()
            }
        } message: {
            Text("LumenDesk analyzes audio on this device to drive the lights in \(room.name). It does not keep recordings.")
        }
        .managedActionConfirmations(manager)
    }

    /// Reopening shows the source this room is really on, not the default.
    private func showWhatIsRunning() {
        guard let show else { return }
        source = LiveGuidance.Source(show.capture)
        if case .file(let url) = show.capture { audioFile = url }
    }

    // MARK: Actions

    /// Start, or the two things that can be done with a running show, in reach
    /// whatever the scroll position. Closing is not stopping.
    private var actionBar: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let conflict {
                Label(conflict, systemImage: "speaker.wave.2.circle")
                    .font(.polarUI(12))
                    .foregroundStyle(Polar.pending)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let show {
                Label("\(show.sourceName) · \(responseName)", systemImage: "waveform")
                    .font(.polarUI(13, weight: .medium))
                    .foregroundStyle(Polar.select)
                    .accessibilityIdentifier("live-source")
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { keepButton; stopButton }
                    VStack(spacing: 8) { keepButton; stopButton }
                }
            } else {
                Button {
                    if manager.isDemoMode || source == .midiClock || audioAcknowledged {
                        start()
                    } else {
                        confirmingLocalAudio = true
                    }
                } label: {
                    Text("Start Live").frame(maxWidth: .infinity)
                }
                .buttonStyle(PolarButtonStyle(kind: .prominent))
                .disabled(capture == nil || conflict != nil)
                .accessibilityHint(capture == nil ? "Choose an audio file first" : "Starts in \(room.name) only")
                .accessibilityIdentifier("live-start")
            }
            Text(LiveGuidance.endingNote())
                .font(.polarUI(12))
                .foregroundStyle(Polar.meter)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, PolarSpacing.md)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Polar.desk)
        .overlay(alignment: .top) { Rectangle().fill(Polar.ruleSoft).frame(height: 1) }
        .polarPinnedBar()
    }

    private var keepButton: some View {
        Button { dismiss() } label: { Text("Keep running").frame(maxWidth: .infinity) }
            .buttonStyle(PolarButtonStyle(kind: .quiet))
            .accessibilityHint("Closes this. The show goes on, and the room shows a Stop button.")
            .accessibilityIdentifier("live-keep")
    }

    private var stopButton: some View {
        Button(action: stop) { Text("Stop and restore").frame(maxWidth: .infinity) }
            .buttonStyle(PolarButtonStyle(kind: .danger))
            .keyboardShortcut(".", modifiers: .command)
            .desktopHelp("Stop and put the lights back (\u{2318}.)")
            .accessibilityIdentifier("live-stop")
    }

    // MARK: Stage

    /// The room as light: each fixture's glow at its place on the plan,
    /// with the session state in the middle.
    private var stage: some View {
        GeometryReader { geometry in
            ZStack {
                RoundedRectangle(cornerRadius: Polar.radiusStage, style: .continuous)
                    .fill(Polar.stage)
                PolarStageGrid(spacing: 40)
                    .stroke(Polar.wall.opacity(0.55), lineWidth: 0.5)
                ForEach(roomLights) { light in
                    let anchor = room.anchor(for: light.id)
                    LiveStageGlow(light: light, size: min(geometry.size.width, geometry.size.height) * 0.55)
                        .position(x: geometry.size.width * (0.1 + 0.8 * anchor.x),
                                  y: geometry.size.height * (0.1 + 0.8 * anchor.y))
                }
                VStack(spacing: 6) {
                    Text("\(isRunning ? "Live" : "Ready") \u{00B7} \(responseName)")
                        .font(.polarDisplay(22, weight: .bold))
                    Text(roomLights.isEmpty ? "No lights in \(room.name) yet"
                                            : roomLights.prefix(6).map(\.label).joined(separator: " \u{00B7} "))
                        .font(.polarUI(12))
                        .foregroundStyle(Polar.meter)
                        .lineLimit(2)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: geometry.size.width * 0.7)
                }
                .padding(12)
                .background(Polar.stage.opacity(0.94), in: RoundedRectangle(cornerRadius: 14))
            }
            .clipShape(RoundedRectangle(cornerRadius: Polar.radiusStage, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Polar.radiusStage, style: .continuous)
                .stroke(Polar.ruleSoft, lineWidth: 1))
        }
        .accessibilityElement(children: .combine)
    }

    private var responseName: String {
        RoomLiveResponse.allCases.first { $0.preset == preset }?.rawValue ?? preset.displayName
    }

    // MARK: Controls

    private var controls: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let failure { failureCard(failure) }
            sourcePicker
            if isRunning { LiveInputStatus(controller: manager.musicModeController) }
            if manager.liveShows.contains(where: { $0.scope != scope }) {
                sharedRooms
            }

            PolarSectionLabel("Response in \(room.name)").padding(.top, 6)
            ForEach(RoomLiveResponse.allCases) { item in responseRow(item) }

            if manager.isDemoMode && source == .platform { groovePicker }

            studioChoreographyDrawer
        }
        .padding(PolarSpacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var sharedRooms: some View {
        let shows = manager.liveShows
        return VStack(alignment: .leading, spacing: 8) {
            PolarSectionLabel("Shared source")
            if let sourceName = shows.first?.sourceName {
                Label(sourceName, systemImage: "waveform").font(.polarUI(14, weight: .semibold))
            }
            ForEach(shows, id: \.scope) { roomShow in
                let response = manager.musicPreset(for: roomShow.scope)
                let name = RoomLiveResponse.allCases.first { $0.preset == response }?.rawValue ?? response.displayName
                HStack {
                    Text(manager.scopeDisplayName(roomShow.scope))
                    Spacer(minLength: 6)
                    Text(name).foregroundStyle(Polar.meter)
                }
                .font(.polarUI(13))
                .accessibilityElement(children: .combine)
            }
        }
        .polarPanel(fill: Polar.desk, padding: 12)
    }

    private var sourcePicker: some View {
        VStack(alignment: .leading, spacing: 8) {
            PolarSectionLabel("Listen to")
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) { sourceButtons }
                VStack(alignment: .leading, spacing: 0) { sourceButtons }
            }
            if isRunning {
                Text("Stop to change the source.").font(.polarUI(12)).foregroundStyle(Polar.meter)
            }
            if source == .file {
                VStack(alignment: .leading, spacing: 6) {
                    Text(audioFile?.lastPathComponent ?? "No file chosen")
                        .font(.polarUI(13, weight: .semibold))
                        .fixedSize(horizontal: false, vertical: true)
                    if let fileProblem {
                        Label(fileProblem, systemImage: "exclamationmark.triangle.fill")
                            .font(.polarUI(12))
                            .foregroundStyle(Polar.attention)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Button(audioFile == nil ? "Choose a file\u{2026}" : "Choose another\u{2026}") { choosingFile = true }
                        .buttonStyle(PolarButtonStyle(kind: audioFile == nil ? .prominent : .quiet, compact: true))
                        .disabled(isRunning)
                }
            }
            Text(LiveGuidance.instructions(for: source, inSampleRoom: manager.isDemoMode))
                .font(.polarUI(12))
                .foregroundStyle(Polar.meter)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("live-guidance")
        }
    }

    private var sourceButtons: some View {
        ForEach(LiveGuidance.Source.allCases) { item in
            Button(item.title()) { source = item }
                .buttonStyle(PolarButtonStyle(kind: source == item ? .selected : .quiet, compact: true))
                .fixedSize()
                .disabled(isRunning && source != item)
                .accessibilityAddTraits(source == item ? .isSelected : [])
        }
    }

    private func failureCard(_ failure: LiveStartFailure) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Live didn\u{2019}t start").font(.polarUI(13, weight: .semibold))
                    Text("\(failure.message) The lights are as they were.")
                        .font(.polarUI(12))
                        .foregroundStyle(Polar.meter)
                }
                .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Polar.attention)
            }
            .accessibilityElement(children: .combine)
            PolarToolRow(spacing: 8) {
                if failure.opensSettings {
                    Button("Open Settings") {
                        PlatformOpener.openSettings(macPane: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
                    }
                    .buttonStyle(PolarButtonStyle(kind: .prominent, compact: true))
                }
                if failure.capture == .platformDefault {
                    Button("Use an audio file") {
                        source = .file
                        manager.liveFailure = nil
                    }
                    .buttonStyle(PolarButtonStyle(kind: .quiet, compact: true))
                }
                if case .file = failure.capture {
                    Button("Choose another file") { choosingFile = true }
                        .buttonStyle(PolarButtonStyle(kind: .quiet, compact: true))
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Polar.attentionFill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityIdentifier("live-failure")
    }

    private func responseRow(_ item: RoomLiveResponse) -> some View {
        let chosen = preset == item.preset
        return Button { manager.setMusicPreset(item.preset, for: scope) } label: {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: item.symbol)
                    .font(.polarUI(14, weight: .semibold))
                    .foregroundStyle(chosen ? Polar.select : Polar.meter)
                    .frame(minWidth: 20)
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.rawValue).font(.polarUI(14, weight: .semibold))
                    Text(item.summary)
                        .font(.polarUI(12))
                        .foregroundStyle(Polar.meter)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .multilineTextAlignment(.leading)
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(chosen ? Polar.accent.opacity(0.14) : Polar.raised.opacity(0.7)))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(chosen ? Polar.accent : Polar.ruleSoft, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }

    private var groovePicker: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Sample rhythm").font(.polarUI(13))
            Picker("Sample rhythm", selection: Binding(
                get: { manager.musicModeController.selectedGrooveID },
                set: { manager.musicModeController.setGroove($0) }
            )) {
                ForEach(MusicGroove.all) { groove in
                    Text("\(groove.name) \u{00B7} \(Int(groove.bpm)) BPM").tag(groove.id)
                }
            }
            .labelsHidden()
            .fixedSize()
        }
        .frame(minHeight: PolarTouch.minimum)
    }

    private var studioChoreographyDrawer: some View {
        DisclosureGroup(isExpanded: $showingStudioControls) {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("STUDIO CHOREOGRAPHY PRESET")
                        .font(LumenType.instrumentLabel(size: 10))
                        .tracking(1.1)
                        .foregroundStyle(Lumen.meter)
                    Picker("Preset", selection: Binding(
                        get: { preset },
                        set: { manager.setMusicPreset($0, for: scope) }
                    )) {
                        // Custom is only listed where it is what is playing.
                        ForEach(MusicModePreset.allCases.filter { $0 != .custom || preset == .custom }) { preset in
                            Text(preset.displayName).tag(preset)
                        }
                    }
                    .pickerStyle(.menu)
                    Text(preset.summary)
                        .font(LumenType.body(size: 11))
                        .foregroundStyle(Lumen.meter)
                }

                // Reads the playing track from Music and Spotify on this Mac.
                // iOS apps can't ask that of each other.
                #if os(macOS)
                Divider()

                VStack(alignment: .leading, spacing: 8) {
                    Toggle("Follow Apple Music & Spotify beat maps", isOn: Binding(
                        get: { manager.musicModeConfiguration.followsPlaybackApps },
                        set: { enabled in
                            var updated = manager.musicModeConfiguration
                            updated.followsPlaybackApps = enabled
                            manager.setMusicModeConfiguration(updated)
                        }
                    ))
                    .font(LumenType.body(size: 13, weight: .semibold))
                    Text(manager.musicModeController.beatMapStatus.summary)
                        .font(LumenType.body(size: 11))
                        .foregroundStyle(Lumen.meter)
                }
                #endif

                Divider()

                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("Light timing offset")
                            .font(LumenType.body(size: 13, weight: .semibold))
                        Spacer()
                        let offsetMS = Int((manager.musicModeConfiguration.outputLatencyOffset * 1000).rounded())
                        Text("\(offsetMS >= 0 ? "+" : "")\(offsetMS) ms")
                            .font(LumenType.readout(size: 11, weight: .semibold))
                            .foregroundStyle(Lumen.meter)
                    }
                    Slider(
                        value: Binding(
                            get: { manager.musicModeConfiguration.outputLatencyOffset },
                            set: { newValue in
                                var updated = manager.musicModeConfiguration
                                updated.outputLatencyOffset = newValue
                                manager.previewMusicModeConfiguration(updated)
                            }
                        ),
                        in: -MusicModeConfiguration.latencyOffsetLimit ... MusicModeConfiguration.latencyOffsetLimit,
                        onEditingChanged: { editing in
                            if !editing {
                                manager.setMusicModeConfiguration(manager.musicModeConfiguration)
                            }
                        }
                    )
                    .tint(Lumen.ember)
                    .frame(minHeight: PolarTouch.minimum)
                    .accessibilityLabel("Light timing offset, every room")

                    VStack(alignment: .leading, spacing: 6) {
                        Button("Tap Light Pulse") {
                            manager.musicModeController.recordCalibrationTap(scope: scope)
                        }
                        .buttonStyle(PolarButtonStyle(kind: .quiet, compact: true))
                        .disabled(!manager.musicModeController.hasCalibrationGrid(for: scope))

                        if let suggested = manager.musicModeController.calibratedLatencyOffset(
                            from: manager.musicModeConfiguration.outputLatencyOffset,
                            scope: scope
                        ) {
                            let suggestedMS = Int((suggested * 1000).rounded())
                            Button("Apply \(suggestedMS >= 0 ? "+" : "")\(suggestedMS) ms") {
                                var updated = manager.musicModeConfiguration
                                updated.outputLatencyOffset = suggested
                                manager.setMusicModeConfiguration(updated)
                                manager.musicModeController.resetCalibrationTaps()
                            }
                            .buttonStyle(PolarButtonStyle(kind: .prominent, compact: true))
                        } else {
                            let taps = manager.musicModeController.calibrationTapCount(for: scope)
                            Text(taps > 0 ? "\(taps) tap\(taps == 1 ? "" : "s") recorded" : "Tap with the visible light pulse while running to calibrate network latency.")
                                .font(LumenType.body(size: 11))
                                .foregroundStyle(Lumen.meter)
                        }
                    }
                }

                Divider()

                VStack(alignment: .leading, spacing: 8) {
                    Toggle("Photosensitivity safe mode (clamp rapid flashes)", isOn: Binding(
                        get: { manager.musicModeConfiguration.photosensitivitySafeMode },
                        set: { safe in
                            var updated = manager.musicModeConfiguration
                            updated.photosensitivitySafeMode = safe
                            manager.setMusicModeConfiguration(updated)
                        }
                    ))
                    .font(LumenType.body(size: 13, weight: .semibold))

                    Toggle("Allow downbeat flash accents", isOn: Binding(
                        get: { manager.musicModeConfiguration.allowsFlashes },
                        set: { flashes in
                            var updated = manager.musicModeConfiguration
                            updated.allowsFlashes = flashes
                            if flashes && updated.flashIntensity == 0 {
                                updated.flashIntensity = 0.42
                                updated.maximumFlashFrequency = 1.5
                            }
                            manager.setMusicModeConfiguration(updated)
                        }
                    ))
                    .font(LumenType.body(size: 13))
                    .disabled(manager.musicModeConfiguration.photosensitivitySafeMode)
                }

                if !roomLights.isEmpty {
                    Divider()

                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("ROOM SWEEP & FIXTURE ROLES")
                                .font(LumenType.instrumentLabel(size: 10))
                                .tracking(1.1)
                                .foregroundStyle(Lumen.meter)
                            Spacer()
                            Picker("Sweep", selection: Binding(
                                get: { topology.layout },
                                set: { newLayout in
                                    var updated = topology
                                    updated.layout = newLayout
                                    manager.setFixtureTopology(updated, for: scope)
                                }
                            )) {
                                ForEach(FixtureTopologyLayout.allCases) { layout in
                                    Text(layout.displayName).tag(layout)
                                }
                            }
                            .labelsHidden()
                            .frame(width: 150)
                        }

                        ForEach(roomLights) { light in
                            HStack {
                                Circle()
                                    .fill(light.isOn ? light.color : Lumen.rule)
                                    .frame(width: 10, height: 10)
                                Text(light.label)
                                    .font(LumenType.body(size: 12, weight: .semibold))
                                    .lineLimit(1)
                                Spacer()
                                Picker(light.label, selection: Binding(
                                    get: { topology.role(for: light.id) },
                                    set: { newRole in
                                        var updated = topology
                                        if newRole == .auto {
                                            updated.roles.removeValue(forKey: light.id)
                                        } else {
                                            updated.roles[light.id] = newRole
                                        }
                                        manager.setFixtureTopology(updated, for: scope)
                                    }
                                )) {
                                    ForEach(FixtureRole.selectable(whileRunning: isRunning,
                                                                   current: topology.role(for: light.id))) { role in
                                        Text(role.displayName).tag(role)
                                    }
                                }
                                .labelsHidden()
                                .frame(width: 118)
                                .frame(minHeight: PolarTouch.minimum)
                                .disabled(isRunning && topology.role(for: light.id) == .off)
                                .accessibilityLabel("\(light.label) role")
                            }
                        }
                        if isRunning {
                            Text("Lights join or leave a show only while it is stopped, so Off can\u{2019}t be set or cleared now. Every other role changes straight away.")
                                .font(LumenType.body(size: 12))
                                .foregroundStyle(Lumen.meter)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
            .padding(.top, 10)
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Soundcheck")
                        .font(.polarUI(13, weight: .semibold))
                    Text("Presets, timing, flash safety, light roles and sweep direction")
                        .font(LumenType.body(size: 11))
                        .foregroundStyle(Lumen.meter)
                }
                .multilineTextAlignment(.leading)
                Spacer()
                Text(preset.displayName)
                    .font(LumenType.readout(size: 11, weight: .semibold))
                    .foregroundStyle(Lumen.ember)
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Polar.desk))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Polar.ruleSoft, lineWidth: 1))
    }

    private func start() {
        guard let capture else { return }
        // This room's response over the app-wide timing and flash safety.
        var configuration = manager.musicConfiguration(for: scope)
        configuration.restorePreviousState = true
        configuration.usesSyntheticDemoPattern = manager.isDemoMode && source == .platform
        manager.startMusicMode(configuration: configuration, scope: scope,
                               reducedMotion: reduceMotion, capture: capture)
    }

    private func stop() {
        manager.stopEffect(scope: scope, restore: true)
    }
}

private struct LiveInputStatus: View {
    @ObservedObject var controller: AudioReactiveSessionController

    var body: some View {
        let snapshot = controller.latestSnapshot
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Image(systemName: statusSymbol)
                    .foregroundStyle(statusColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text(controller.sourceStatus.displayName)
                        .font(LumenType.body(size: 13, weight: .semibold))
                    Text(controller.beatMapStatus.isPlayingMap
                         ? controller.beatMapStatus.summary
                         : controller.inputHealth.displayName)
                        .font(LumenType.body(size: 11))
                        .foregroundStyle(Lumen.meter)
                }
                Spacer()
                if controller.sourceStatus.isActiveCapture {
                    if snapshot.tempo > 0 {
                        Text("\(Int(snapshot.tempo.rounded())) BPM · \(max(1, snapshot.metre))/4")
                            .font(LumenType.readout(size: 10, weight: .semibold))
                            .foregroundStyle(Lumen.graphite)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Lumen.canvas, in: Capsule())
                    }
                    Text("LIVE")
                        .font(LumenType.instrumentLabel(size: 10))
                        .foregroundStyle(Polar.select)
                }
            }

            if controller.sourceStatus.isActiveCapture {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 5) {
                        let metre = max(2, min(8, snapshot.metre))
                        ForEach(0..<metre, id: \.self) { beat in
                            let isActiveBeat = (snapshot.beatInBar % metre) == beat && snapshot.tempo > 0
                            Circle()
                                .fill(isActiveBeat ? (beat == 0 ? Lumen.ember : Lumen.verdigris) : Lumen.graphite.opacity(0.18))
                                .frame(width: beat == 0 ? 8 : 6, height: beat == 0 ? 8 : 6)
                        }
                    }

                    HStack(spacing: 10) {
                        telemetryBar(label: "LOW", value: snapshot.bass, tint: Lumen.ember)
                        telemetryBar(label: "MID", value: snapshot.mids, tint: Lumen.ochre)
                        telemetryBar(label: "HIGH", value: snapshot.highs, tint: Lumen.verdigris)
                    }
                }
            }
        }
        .padding(14)
        .background(statusColor.opacity(0.09), in: RoundedRectangle(cornerRadius: 11))
        .overlay(RoundedRectangle(cornerRadius: 11).stroke(statusColor.opacity(0.35), lineWidth: 1))
    }

    private func telemetryBar(label: String, value: Double, tint: Color) -> some View {
        let clamped = max(0, min(1, value))
        return HStack(spacing: 4) {
            Text(label)
                .font(LumenType.instrumentLabel(size: 8))
                .foregroundStyle(Lumen.meter)
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Lumen.graphite.opacity(0.14))
                    .frame(width: 34, height: 5)
                Capsule()
                    .fill(tint)
                    .frame(width: max(3, 34 * clamped), height: 5)
            }
        }
    }

    private var statusSymbol: String {
        switch controller.sourceStatus {
        case .permissionDenied, .unavailable: return "exclamationmark.triangle.fill"
        case .idle: return "waveform"
        case .midiClock: return "metronome.fill"
        default: return "waveform.circle.fill"
        }
    }

    private var statusColor: Color {
        switch controller.sourceStatus {
        case .permissionDenied, .unavailable: return Lumen.fail
        case .idle: return Lumen.graphite
        default: return Lumen.verdigris
        }
    }
}

/// One fixture's glow on the Live stage. Observes the light so the glow
/// follows what a running session is doing to it.
private struct LiveStageGlow: View {
    @AppStorage(AppPreferenceKey.subduedLighting) private var subdued = false
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @ObservedObject var light: LightDevice
    let size: CGFloat

    var body: some View {
        let lit = light.isOn && !light.isStale && !subdued && !reduceTransparency
        ZStack {
            Circle()
                .fill(RadialGradient(colors: [light.color.opacity(lit ? 0.30 * (0.4 + light.brightness * 0.6) : 0), .clear],
                                     center: .center, startRadius: 4, endRadius: size / 2))
                .frame(width: size, height: size)
            GlowingOrb(color: light.color, level: light.brightness, isOn: light.isOn,
                       silhouette: LightPageModel.resolve(light).silhouette, size: 14, stale: light.isStale)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
