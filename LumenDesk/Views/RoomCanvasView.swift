import SwiftUI
import Combine
import Foundation
import UniformTypeIdentifiers

// MARK: - Direction A session state

/// View state for the foreground room session. Desired and observed fixture
/// state remain in `LightManager`; this store only remembers where the person
/// is looking and which direct-manipulation tool is open.
@MainActor
final class RoomCanvasSessionStore: ObservableObject {
    @Published var selectedRoomID: UUID?
    @Published var selectedFixtureIDs: Set<String> = []
    @Published var showingComposer = false
    @Published var showingAddOrRepair = false
    @Published var showingLive = false
    @Published var showingSettings = false
    @Published var showingLooks = false
    /// The Look open in the composer for editing; nil composes a new one.
    @Published var editingLookID: UUID?
    /// The light whose page is open in the detail column, replacing the
    /// Room Stage until the person goes back.
    @Published var editorDeviceID: String?
    /// "Save current as a Look" prompt, owned by the shell so ⌘S works
    /// whether the Room Stage or a Light Page is showing.
    @Published var namingCurrentLook = false
    /// A sheet waiting for a sibling sheet to finish dismissing.
    private(set) var pendingSheet: RoomCanvasSheet?
    private var selectionRoomID: UUID?

    /// The sheet on screen, if any. The shell hangs five sibling sheets
    /// off one view; only one can be presented at a time.
    var presentedSheet: RoomCanvasSheet? {
        if showingComposer { return .composer }
        if showingAddOrRepair { return .addLights }
        if showingLive { return .live }
        if showingSettings { return .settings }
        if showingLooks { return .looks }
        return nil
    }

    func isShowing(_ sheet: RoomCanvasSheet) -> Bool {
        switch sheet {
        case .composer: return showingComposer
        case .addLights: return showingAddOrRepair
        case .live: return showingLive
        case .settings: return showingSettings
        case .looks: return showingLooks
        }
    }

    func setShowing(_ sheet: RoomCanvasSheet, _ value: Bool) {
        switch sheet {
        case .composer: showingComposer = value
        case .addLights: showingAddOrRepair = value
        case .live: showingLive = value
        case .settings: showingSettings = value
        case .looks: showingLooks = value
        }
    }

    /// Presents `sheet`, dismissing any sibling first. With a sibling up,
    /// the new sheet follows once the dismissal has had time to finish;
    /// presenting both in one transaction is dropped by SwiftUI on macOS 13.
    func present(_ sheet: RoomCanvasSheet, editingLook lookID: UUID? = nil,
                 handoffDelay: TimeInterval = 0.35) {
        let current = presentedSheet
        if current == sheet { return }
        if sheet == .composer { editingLookID = lookID }
        for other in RoomCanvasSheet.allCases where other != sheet { setShowing(other, false) }
        guard current != nil else {
            pendingSheet = nil
            setShowing(sheet, true)
            return
        }
        pendingSheet = sheet
        DispatchQueue.main.asyncAfter(deadline: .now() + handoffDelay) { [weak self] in
            guard let self, self.pendingSheet == sheet else { return }
            self.pendingSheet = nil
            if sheet == .composer { self.editingLookID = lookID }
            self.setShowing(sheet, true)
        }
    }

    /// Opens a light's page and keeps the stage selection on that light,
    /// so the composer and Identify follow Prev / Next.
    func openLightPage(_ id: String) {
        editorDeviceID = id
        selectedFixtureIDs = [id]
    }

    func select(_ room: Room, devices: [LightDevice]) {
        selectedRoomID = room.id
        selectedFixtureIDs = Set(devices.map(\.id))
        selectionRoomID = room.id
        editorDeviceID = nil
    }

    @discardableResult
    func select(roomID: UUID, rooms: [Room], devices: [LightDevice]) -> Bool {
        guard let room = rooms.first(where: { $0.id == roomID }) else { return false }
        select(room, devices: devices.filter { room.lightIDs.contains($0.id) })
        return true
    }

    func reconcile(rooms: [Room], devices: [LightDevice]) {
        if selectedRoomID == nil || !rooms.contains(where: { $0.id == selectedRoomID }) {
            selectedRoomID = rooms.first?.id
        }
        guard let room = rooms.first(where: { $0.id == selectedRoomID }) else {
            selectedFixtureIDs = []
            selectionRoomID = nil
            return
        }
        let knownIDs = Set(devices.map(\.id))
        let available = room.lightIDs.filter(knownIDs.contains)
        if selectionRoomID != room.id {
            selectedFixtureIDs = Set(available)
            selectionRoomID = room.id
        } else {
            selectedFixtureIDs = RoomWorkspaceSelection.reconciled(
                selected: selectedFixtureIDs,
                available: available
            )
        }
        if let editorDeviceID, !available.contains(editorDeviceID) {
            self.editorDeviceID = nil
        }
    }
}

enum RoomCanvasSheet: CaseIterable, Equatable {
    case composer, addLights, live, settings, looks
}

enum RoomCanvasStatus: Int, CaseIterable, Equatable {
    case confirmed
    case pending
    case changedElsewhere
    case needsAttention

    var title: String {
        switch self {
        case .confirmed: return "Confirmed"
        case .pending: return "Pending"
        case .changedElsewhere: return "Changed elsewhere"
        case .needsAttention: return "Needs attention"
        }
    }

    var symbol: String {
        switch self {
        case .confirmed: return "checkmark.circle.fill"
        case .pending: return "clock.fill"
        case .changedElsewhere: return "arrow.triangle.2.circlepath.circle.fill"
        case .needsAttention: return "exclamationmark.triangle.fill"
        }
    }

    var color: Color {
        switch self {
        case .confirmed: return Lumen.verdigris
        case .pending: return Lumen.warn
        case .changedElsewhere: return Polar.changed
        case .needsAttention: return Lumen.fail
        }
    }

    @MainActor
    static func resolve(_ lights: [LightDevice], manager: LightManager) -> RoomCanvasStatus {
        if lights.contains(where: { $0.isStale || manager.commandState(for: $0.id).phase == .failed }) {
            return .needsAttention
        }
        if lights.contains(where: {
            let phase = manager.commandState(for: $0.id).phase
            return phase == .queued || phase == .sending || phase == .applied
        }) {
            return .pending
        }
        if lights.contains(where: { manager.externalChanges[$0.id] != nil }) {
            return .changedElsewhere
        }
        return .confirmed
    }
}

struct RoomCanvasStatusBadge: View {
    let status: RoomCanvasStatus
    var compact = false

    var body: some View {
        Label(status.title, systemImage: status.symbol)
            .font(LumenType.body(size: compact ? 12 : 13, weight: .semibold))
            .foregroundStyle(status.color)
            .padding(.horizontal, compact ? 8 : 10)
            .padding(.vertical, compact ? 5 : 7)
            .background(
                Capsule(style: .continuous)
                    .fill(status.color.opacity(status == .changedElsewhere ? 0.08 : 0.11))
            )
            .overlay(
                Capsule(style: .continuous)
                    .stroke(status.color.opacity(0.42), lineWidth: 1)
            )
            .accessibilityLabel("Status: \(status.title)")
    }
}

// MARK: - Changed elsewhere

/// What changed outside LumenDesk on these fixtures, and the two answers to
/// it: put the lights back, or keep what they now show. It names the light,
/// shows each value before and after, says when the difference was read, and
/// states what is known about the cause without naming an app the light
/// never reported.
struct ExternalChangeNotice: View {
    @EnvironmentObject private var manager: LightManager
    let deviceIDs: Set<String>
    /// How many fixtures are spelled out before the rest are only counted.
    var limit = 3

    var body: some View {
        let changes = manager.externalChanges(in: deviceIDs)
        if !changes.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                ForEach(Array(changes.prefix(limit))) { change in
                    ExternalChangeRow(
                        change: change,
                        name: manager.device(withID: change.deviceID)?.label ?? "A fixture"
                    )
                }
                if changes.count > limit {
                    Text("And \(changes.count - limit) more in this selection.")
                        .font(.polarUI(12))
                        .foregroundStyle(Polar.meter)
                }
                HStack(spacing: 8) {
                    Button(changes.count == 1 ? "Put it back" : "Put \(changes.count) back") {
                        manager.overrideExternalChange(deviceIDs: deviceIDs)
                    }
                    .buttonStyle(PolarButtonStyle(kind: .prominent, compact: true))
                    .help("Send what these lights showed before the change. Undo returns to the change.")
                    Button("Keep this") {
                        manager.acknowledgeExternalChange(deviceIDs: deviceIDs)
                    }
                    .buttonStyle(PolarButtonStyle(kind: .quiet, compact: true))
                    .help("Accept what these lights show now as the current state.")
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Polar.changed.opacity(0.08),
                        in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(Polar.changed.opacity(0.42), lineWidth: 1))
        }
    }
}

private struct ExternalChangeRow: View {
    let change: ExternalChange
    let name: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("\(name) changed outside LumenDesk",
                  systemImage: RoomCanvasStatus.changedElsewhere.symbol)
                .font(.polarUI(12, weight: .semibold))
                .foregroundStyle(Polar.chalk)
            ForEach(change.differences) { difference in
                line(difference)
                    .font(.polarMono(12))
                    .foregroundStyle(Polar.chalk)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel(difference.summary)
            }
            Text(change.timingStatement { $0.formatted(date: .omitted, time: .shortened) })
                .font(.polarUI(12))
                .foregroundStyle(Polar.meter)
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 2) {
                Text(change.originTitle)
                    .font(.polarUI(12, weight: .semibold))
                    .foregroundStyle(Polar.chalk)
                Text(change.originStatement)
                    .font(.polarUI(12))
                    .foregroundStyle(Polar.meter)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// One wrapped line per value: "Brightness  40% → 80%". Colours carry a
    /// swatch beside the hex, so the change reads without decoding it. Built
    /// in typed steps: one long `+` chain is slow for the type checker.
    private func line(_ difference: ExternalChange.Difference) -> Text {
        let title: Text = Text(verbatim: "\(difference.field.title)  ").foregroundColor(Polar.meter)
        let before: Text = swatch(difference.before, field: difference.field)
            + Text(verbatim: difference.before)
        let arrow: Text = Text(verbatim: "  \u{2192}  ").foregroundColor(Polar.meter)
        let after: Text = swatch(difference.after, field: difference.field)
            + Text(verbatim: difference.after)
        return title + before + arrow + after
    }

    private func swatch(_ value: String, field: ExternalChange.Field) -> Text {
        guard field == .colour, let rgb = ExternalChange.rgbValue(hex: value) else {
            return Text(verbatim: "")
        }
        let dot: Text = Text(Image(systemName: "circle.fill")).foregroundColor(Color(hex: rgb))
        return dot + Text(verbatim: " ")
    }
}

// MARK: - Room-first shell

struct RoomCanvasShellView: View {
    @EnvironmentObject private var manager: LightManager
    @StateObject private var session = RoomCanvasSessionStore()
    @AppStorage(AppPreferenceKey.roomCanvasOpenRequest) private var openRoomRequest = ""
    let startInSetup: Bool
    let onPrepared: () -> Void
    @State private var handledInitialSetup: Bool = false
    @State private var currentLookName: String = ""

    init(startInSetup: Bool = false, onPrepared: @escaping () -> Void = {}) {
        self.startInSetup = startInSetup
        self.onPrepared = onPrepared
    }

    private var selectedRoom: Room? {
        manager.rooms.first { $0.id == session.selectedRoomID }
    }

    private var editorDevice: LightDevice? {
        guard let id = session.editorDeviceID else { return nil }
        return manager.devices.first { $0.id == id }
    }

    var body: some View {
        VStack(spacing: 0) {
            if manager.isDemoMode { roomCanvasDemoBanner }
            NavigationSplitView {
                RoomCanvasSidebar(session: session)
                    #if os(macOS)
                    .navigationSplitViewColumnWidth(min: 184, ideal: 218, max: 280)
                    #endif
            } detail: {
                NavigationStack {
                    if let editorDevice {
                        LightPageView(
                            device: editorDevice,
                            navigate: { session.openLightPage($0) },
                            close: { session.editorDeviceID = nil }
                        )
                        .id(editorDevice.id)
                    } else if let selectedRoom {
                        RoomCanvasWorkspace(room: selectedRoom, session: session)
                    } else {
                        RoomCanvasEmptyState(openSetup: { session.showingAddOrRepair = true })
                    }
                }
            }
            .navigationSplitViewStyle(.balanced)
        }
        .font(LumenType.body())
        .foregroundStyle(Lumen.graphite)
        .tint(Lumen.ember)
        .background(Lumen.canvas)
        .onReceive(NotificationCenter.default.publisher(for: .lumenCommand)) { notification in
            guard let command = LumenCommandBus.command(from: notification) else { return }
            handle(command)
        }
        .overlay(alignment: .bottom) { statusOverlays }
        .onAppear {
            session.reconcile(rooms: manager.rooms, devices: manager.devices)
            consumeOpenRoomRequest(openRoomRequest)
            if startInSetup, !handledInitialSetup {
                handledInitialSetup = true
                session.showingAddOrRepair = true
            }
        }
        .onReceive(manager.$rooms) { rooms in
            session.reconcile(rooms: rooms, devices: manager.devices)
            consumeOpenRoomRequest(openRoomRequest)
        }
        .onReceive(manager.$devices) { devices in
            session.reconcile(rooms: manager.rooms, devices: devices)
        }
        .onReceive(NotificationCenter.default.publisher(for: .lumenSaveCurrentLook)) { _ in
            beginSaveCurrentLook()
        }
        .alert("Save current as a Look", isPresented: $session.namingCurrentLook) {
            TextField("Look name", text: $currentLookName)
            Button("Cancel", role: .cancel) {}
            Button("Save") {
                guard let selectedRoom else { return }
                _ = manager.captureLook(name: currentLookName, deviceIDs: Set(selectedRoom.lightIDs))
            }
            .disabled(currentLookName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        } message: {
            Text("Captures the power, colour, brightness, and supported spatial output in \(selectedRoom?.name ?? "this room").")
        }
        .onChange(of: openRoomRequest) { request in
            consumeOpenRoomRequest(request)
        }
        .sheet(isPresented: $session.showingComposer, onDismiss: {
            manager.stopSceneRehearsal(restore: true)
            session.editingLookID = nil
        }) {
            if let selectedRoom {
                LookComposerView(
                    room: selectedRoom,
                    initialSelection: session.selectedFixtureIDs,
                    editing: session.editingLookID.flatMap { id in manager.scenes.first { $0.id == id } }
                )
                .environmentObject(manager)
            }
        }
        .sheet(isPresented: $session.showingAddOrRepair) {
            AddOrRepairRoomView(
                selectedRoomID: $session.selectedRoomID,
                onFinish: onPrepared
            )
                .environmentObject(manager)
        }
        .sheet(isPresented: $session.showingLive) {
            if let selectedRoom {
                RoomLiveView(room: selectedRoom)
                    .environmentObject(manager)
            }
        }
        .sheet(isPresented: $session.showingSettings) {
            RoomCanvasSettingsView(showsDone: true)
                .sheetFrame(minWidth: 560, idealWidth: 640, minHeight: 460, idealHeight: 540)
                .environmentObject(manager)
        }
        .sheet(isPresented: $session.showingLooks) {
            if let selectedRoom {
                LooksLibraryView(
                    room: selectedRoom,
                    compose: { session.present(.composer) },
                    edit: { look in session.present(.composer, editingLook: look.id) }
                )
                .environmentObject(manager)
            }
        }
    }

    /// Menu-bar commands that act on what this window is showing.
    private func handle(_ command: LumenCommand) {
        switch command {
        case .newLook:
            guard selectedRoom != nil else { return }
            session.present(.composer)
        case .addLights:
            session.present(.addLights)
        case .openLooks:
            guard selectedRoom != nil else { return }
            session.present(.looks)
        case .openLive:
            guard selectedRoom != nil else { return }
            session.present(.live)
        case .identifySelected:
            if let editorDevice {
                manager.identify(editorDevice)
            } else {
                for device in manager.devices where session.selectedFixtureIDs.contains(device.id) {
                    manager.identify(device)
                }
            }
        case .openLightPage:
            guard let room = selectedRoom else { return }
            let ordered = room.lightIDs.filter { session.selectedFixtureIDs.contains($0) }
            if let first = ordered.first { session.openLightPage(first) }
        case .saveLook:
            // The composer saves its own draft; otherwise the shell asks
            // for a name, from the Room Stage or a Light Page alike.
            guard !session.showingComposer, selectedRoom != nil else { return }
            beginSaveCurrentLook()
        case .duplicateLook:
            // The composer duplicates its draft itself.
            guard !session.showingComposer else { return }
            if let lastID = manager.lastSceneResult?.scene.id,
               manager.scenes.contains(where: { $0.id == lastID }) {
                manager.duplicateLook(lastID)
            } else {
                manager.publishError("Apply a Look first, then press \u{2318}D to duplicate it. You can also right-click any Look.")
            }
        }
    }

    private func beginSaveCurrentLook() {
        guard selectedRoom != nil else { return }
        let formatter = DateFormatter()
        formatter.dateFormat = "EEE h:mm a"
        currentLookName = formatter.string(from: Date())
        session.namingCurrentLook = true
    }

    private func consumeOpenRoomRequest(_ request: String) {
        guard !request.isEmpty else { return }
        guard let roomID = UUID(uuidString: request) else {
            openRoomRequest = ""
            return
        }
        guard session.select(roomID: roomID, rooms: manager.rooms, devices: manager.devices) else {
            // A restore can publish rooms after the scene receives the request.
            // Keep it until the room collection arrives instead of opening the
            // wrong room and silently discarding the user's menu-bar choice.
            return
        }
        openRoomRequest = ""
    }

    private var roomCanvasDemoBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "testtube.2")
            Text("Sample Room · no physical fixtures are being controlled")
                .font(LumenType.body(size: 12, weight: .semibold))
            Spacer()
            Button("Return to live") { manager.exitDemoMode() }
                .buttonStyle(.bordered)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .foregroundStyle(Lumen.graphite)
        .background(Lumen.verdigris.opacity(0.14))
        .overlay(alignment: .bottom) { Rectangle().fill(Lumen.verdigris).frame(height: 2) }
    }

    @ViewBuilder
    private var statusOverlays: some View {
        VStack(spacing: 8) {
            if let summary = manager.lastActionSummary,
               !(manager.isDemoMode && summary.localizedCaseInsensitiveContains("Sample Room")) {
                HStack(spacing: 10) {
                    Label(summary, systemImage: "arrow.uturn.backward.circle")
                    if manager.canUndo {
                        Button("Undo") { manager.undo() }
                    }
                    Button {
                        manager.dismissLastActionSummary()
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Dismiss")
                }
                .font(LumenType.body(size: 12, weight: .semibold))
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(Lumen.floor, in: Capsule(style: .continuous))
                .overlay(Capsule(style: .continuous).stroke(Lumen.rule, lineWidth: 1))
            }
            if let error = manager.commandError {
                RoomCanvasCommandToast(
                    message: error,
                    undoAction: manager.commandErrorUndo,
                    dismiss: { manager.commandError = nil }
                )
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 76)
    }
}

private struct RoomCanvasSidebar: View {
    @EnvironmentObject private var manager: LightManager
    @ObservedObject var session: RoomCanvasSessionStore
    @State private var renamingRoomID: UUID? = nil
    @State private var renamedRoomName: String = ""

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                LumenHexMark(size: 26)
                VStack(alignment: .leading, spacing: 0) {
                    Text("LumenDesk")
                        .font(.polarDisplay(17, weight: .bold))
                    Text("Lighting instrument")
                        .font(.polarUI(12))
                        .foregroundStyle(Polar.meter)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.top, 18)
            .padding(.bottom, 14)

            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        PolarSectionLabel("Rooms")
                        Spacer()
                        Text("\(manager.rooms.count)")
                            .font(.polarMono(12))
                            .foregroundStyle(Polar.meter)
                    }
                    .padding(.horizontal, 8)
                    .padding(.bottom, 4)
                    ForEach(Array(manager.rooms.enumerated()), id: \.element.id) { index, room in
                        roomButton(room, index: index)
                    }

                    if !manager.scenes.isEmpty {
                        PolarSectionLabel("Looks")
                            .padding(.horizontal, 8)
                            .padding(.top, 18)
                            .padding(.bottom, 4)
                        ForEach(manager.scenes.prefix(8)) { look in
                            Button {
                                applyFromSidebar(look)
                            } label: {
                                HStack(spacing: 8) {
                                    LookSwatchDots(look: look)
                                    Text(look.name)
                                        .font(.polarUI(13))
                                        .foregroundStyle(Polar.chalk.opacity(0.86))
                                        .lineLimit(1)
                                    Spacer()
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 6)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .help("Apply \u{201C}\(look.name)\u{201D} (switches to its room if needed)")
                            .contextMenu {
                                Button("Apply") { applyFromSidebar(look) }
                                Button("Edit in Composer\u{2026}") {
                                    guard let room = LookDraftBuilder.room(for: look, rooms: manager.rooms,
                                                                           preferring: session.selectedRoomID) else { return }
                                    if room.id != session.selectedRoomID {
                                        session.select(room, devices: manager.devices(in: room))
                                    }
                                    session.present(.composer, editingLook: look.id)
                                }
                                Button("Duplicate Look") { manager.duplicateLook(look.id) }
                                Divider()
                                Button("Open Looks Library") { session.present(.looks) }
                            }
                        }
                    }
                }
                .padding(.horizontal, 8)
            }

            VStack(spacing: 8) {
                Button {
                    session.showingAddOrRepair = true
                } label: {
                    Label("Add lights", systemImage: "plus")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(PolarButtonStyle(kind: .prominent))
                .help("Add or repair lights (⌘N)")

                Button {
                    session.showingSettings = true
                } label: {
                    Label("Settings", systemImage: "gearshape")
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.plain)
                .font(.polarUI(13))
                .foregroundStyle(Polar.meter)
                .padding(.horizontal, 4)

                Text("Select a light to open its page. ⌘, Settings")
                    .font(.polarUI(12))
                    .foregroundStyle(Polar.meter.opacity(0.85))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 4)
            }
            .padding(14)
            .overlay(alignment: .top) { Rectangle().fill(Polar.ruleSoft).frame(height: 1) }
        }
        .background(Lumen.deck)
        .navigationTitle("LumenDesk")
        .alert("Rename room", isPresented: Binding(
            get: { renamingRoomID != nil },
            set: { if !$0 { renamingRoomID = nil } }
        )) {
            TextField("Room name", text: $renamedRoomName)
            Button("Cancel", role: .cancel) { renamingRoomID = nil }
            Button("Save") {
                if let renamingRoomID {
                    manager.renameRoom(renamingRoomID, to: renamedRoomName)
                }
                renamingRoomID = nil
            }
            .disabled(renamedRoomName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        } message: {
            Text("The new name appears anywhere this room can be opened or controlled.")
        }
    }

    /// A sidebar Look applies to the room it belongs to: the open room
    /// when it covers any of its fixtures, otherwise the sidebar switches
    /// to the room holding most of them first. Same apply path as the
    /// room's Looks bar.
    private func applyFromSidebar(_ look: LightingScene) {
        guard let room = LookDraftBuilder.room(for: look, rooms: manager.rooms,
                                               preferring: session.selectedRoomID) else {
            manager.publishError("\u{201C}\(look.name)\u{201D} has no fixtures in any room yet.")
            return
        }
        if room.id != session.selectedRoomID {
            session.select(room, devices: manager.devices(in: room))
        }
        manager.applyLook(look, deviceIDs: Set(room.lightIDs))
    }

    private func roomButton(_ room: Room, index: Int) -> some View {
        let lights = manager.devices(in: room)
        let selected = room.id == session.selectedRoomID
        let status = RoomCanvasStatus.resolve(lights, manager: manager)
        let litCount = lights.filter { $0.isOn && !$0.isStale }.count
        return HStack(spacing: 4) {
            Button {
                session.select(room, devices: lights)
            } label: {
                HStack(spacing: 10) {
                    Circle()
                        .fill(Polar.roomTint(index))
                        .frame(width: 8, height: 8)
                        .shadow(color: Polar.roomTint(index).opacity(litCount > 0 ? 0.9 : 0), radius: 4)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(room.name)
                            .font(.polarUI(13, weight: selected ? .semibold : .regular))
                            .foregroundStyle(Polar.chalk)
                            .lineLimit(1)
                        HStack(spacing: 5) {
                            Text("\(litCount)/\(lights.count) on")
                                .font(.polarMono(12))
                            if status != .confirmed {
                                Image(systemName: status.symbol)
                                    .accessibilityLabel(status.title)
                            }
                        }
                        .foregroundStyle(status == .confirmed ? Polar.meter : status.color)
                    }
                    .layoutPriority(1)
                    Spacer(minLength: 0)
                    if index < 9 {
                        Text("⌘\(index + 1)")
                            .font(.polarMono(12))
                            .foregroundStyle(Polar.meter.opacity(0.7))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .frame(maxWidth: .infinity, alignment: .leading)
            .layoutPriority(1)
            .accessibilityAddTraits(selected ? .isSelected : [])

            Menu {
                Button("Rename Room") { beginRenaming(room) }
                Button("Delete Room", role: .destructive) { manager.deleteRoom(room.id) }
            } label: {
                Image(systemName: "ellipsis")
                    .frame(width: 22, height: 30)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Actions for \(room.name)")
            .help("Rename or delete \(room.name)")
            .menuIndicator(.hidden)
            .fixedSize()
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(selected ? Polar.raisedHi : Color.clear)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .stroke(selected ? Polar.accent.opacity(0.45) : Color.clear, lineWidth: 1)
        )
        .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
    }

    private func beginRenaming(_ room: Room) {
        renamedRoomName = room.name
        renamingRoomID = room.id
    }
}

struct RoomCanvasEmptyState: View {
    let openSetup: () -> Void

    var body: some View {
        VStack(spacing: 18) {
            ZStack {
                RoundedRectangle(cornerRadius: Polar.radiusPanel, style: .continuous)
                    .strokeBorder(Polar.wall, style: StrokeStyle(lineWidth: 1.5, dash: [6, 5]))
                    .frame(width: 132, height: 112)
                LumenHexMark(size: 56)
                    .opacity(0.85)
            }
            Text("Make the room the interface")
                .font(.polarDisplay(30))
                .foregroundStyle(Polar.chalk)
            Text("Find a fixture, identify it in the room, then place it where you expect to find it.")
                .font(.polarUI(15))
                .foregroundStyle(Polar.meter)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 460)
            Button(action: openSetup) {
                Label("Add lights", systemImage: "plus")
            }
            .buttonStyle(PolarButtonStyle(kind: .prominent))
            Text("\u{2318}N")
                .font(.polarMono(11))
                .foregroundStyle(Polar.meter)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Polar.stage)
    }
}

// MARK: - Live Canvas

private struct RoomCanvasWorkspace: View {
    @EnvironmentObject private var manager: LightManager
    let room: Room
    @ObservedObject var session: RoomCanvasSessionStore

    private var currentRoom: Room {
        manager.rooms.first(where: { $0.id == room.id }) ?? room
    }

    private var lights: [LightDevice] { manager.devices(in: currentRoom) }

    private var selection: Binding<Set<String>> {
        Binding(
            get: { session.selectedFixtureIDs },
            set: { session.selectedFixtureIDs = $0 }
        )
    }

    var body: some View {
        GeometryReader { geometry in
            VStack(spacing: 0) {
                header
                if geometry.size.width >= 880 {
                    HStack(spacing: 0) {
                        canvasColumn
                        Divider().overlay(Lumen.rule)
                        VStack(spacing: 0) {
                            lightChecklist(scrolls: true)
                            selectionInspector
                        }
                        .frame(width: min(330, max(280, geometry.size.width * 0.27)))
                    }
                    .frame(maxHeight: .infinity)
                } else {
                    ScrollView {
                        VStack(spacing: 16) {
                            canvasColumn
                                .frame(minHeight: 240, idealHeight: 280)
                            lightChecklist(scrolls: false)
                            selectionInspector
                        }
                    }
                    .frame(maxHeight: .infinity)
                }
                LookShelf(
                    room: currentRoom,
                    compose: { session.showingComposer = true }
                )
                .layoutPriority(1)
            }
        }
        .background(Lumen.canvas)
        .navigationTitle(currentRoom.name)
        .onAppear { reconcileSelection() }
        .onChange(of: room.id) { _ in reconcileSelection(forceAll: true) }
        .onChange(of: currentRoom.lightIDs) { _ in reconcileSelection() }
    }

    private var header: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 14) {
                roomHeading(showsInstruction: true)
                Spacer()
                roomStatus
                headerActions
            }
            VStack(alignment: .leading, spacing: 10) {
                roomHeading(showsInstruction: false)
                HStack(spacing: 10) {
                    roomStatus
                    Spacer(minLength: 4)
                    headerActions
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
        .background(Polar.desk)
        .overlay(alignment: .bottom) { Rectangle().fill(Polar.ruleSoft).frame(height: 1) }
    }

    private func roomHeading(showsInstruction: Bool) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(currentRoom.name)
                .font(.polarDisplay(28, weight: .bold))
                .lineLimit(1)
            if showsInstruction {
                Text(Self.instruction)
                    .font(LumenType.body(size: 12))
                    .foregroundStyle(Lumen.meter)
                    .lineLimit(1)
            }
        }
    }

    #if os(macOS)
    private static let instruction = "Click lights to select, or drag a box across empty floor. Double-click to open; drag a light to move it."
    #else
    private static let instruction = "Tap lights to select. Double-tap to open; drag a light to move it."
    #endif

    /// The room's status. When it reads Changed elsewhere it is also the way
    /// to the answer: it selects the lights that changed, and the selection
    /// panel then says what changed and offers to put them back.
    @ViewBuilder
    private var roomStatus: some View {
        let status = RoomCanvasStatus.resolve(lights, manager: manager)
        if status == .changedElsewhere {
            Button {
                let changed = lights.map(\.id).filter { manager.externalChanges[$0] != nil }
                if !changed.isEmpty { session.selectedFixtureIDs = Set(changed) }
            } label: {
                RoomCanvasStatusBadge(status: status, compact: true)
            }
            .buttonStyle(.plain)
            .help("Select the lights that changed to see what changed and put them back")
            .accessibilityHint("Selects the lights that changed")
        } else {
            RoomCanvasStatusBadge(status: status, compact: true)
        }
    }

    private var headerActions: some View {
        HStack(spacing: 8) {
            Button {
                session.showingLooks = true
            } label: {
                Label("Looks", systemImage: "swatchpalette")
            }
            .buttonStyle(PolarButtonStyle(kind: .quiet, compact: true))
            .help("Looks (⌘L)")
            Button {
                session.showingLive = true
            } label: {
                Label("Live", systemImage: "waveform")
            }
            .buttonStyle(PolarButtonStyle(kind: .quiet, compact: true))
            .help("Live (⇧⌘L)")
            Button {
                manager.scan()
            } label: {
                if manager.isScanning {
                    ProgressView().controlSize(.small)
                } else {
                    Label("Find", systemImage: "arrow.clockwise")
                }
            }
            .buttonStyle(PolarButtonStyle(kind: .quiet, compact: true))
            .disabled(manager.isScanning)
            .help(manager.isScanning ? manager.scanPhase : "Find fixtures on the local network (⌘R)")
        }
    }

    private var canvasColumn: some View {
        VStack(spacing: 0) {
            if lights.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "lightbulb.slash")
                        .font(.system(size: 34, weight: .light))
                    Text("No fixtures placed")
                        .font(LumenType.display(size: 22, weight: .bold))
                    Text("Use Add or repair room to find and place fixtures.")
                        .foregroundStyle(Lumen.meter)
                    Button("Add or repair") { session.showingAddOrRepair = true }
                        .buttonStyle(.borderedProminent)
                        .tint(Lumen.ember)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(30)
            } else {
                if isOffline {
                    OfflineBanner(roomName: currentRoom.name)
                        .padding([.horizontal, .top], 18)
                } else {
                    NeedsAttentionStrip(lights: lights, openSetup: { session.showingAddOrRepair = true })
                        .padding([.horizontal, .top], 18)
                }
                selectionBar
                    .padding([.horizontal, .top], 18)
                DirectionARoomField(
                    room: currentRoom,
                    lights: lights,
                    selection: selection,
                    openLight: { session.editorDeviceID = $0 }
                )
                .padding(18)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Lumen.canvas)
    }

    /// Bulk selection: the count, then All, None and Invert, so changing
    /// which lights the controls act on never means clicking orbs one by one.
    private var selectionBar: some View {
        let available = lights.map(\.id)
        let selectedCount = available.filter { session.selectedFixtureIDs.contains($0) }.count
        return HStack(spacing: 8) {
            Text(selectedCount == 0
                 ? "No lights selected"
                 : "\(selectedCount) of \(available.count) selected")
                .font(.polarMono(12))
                .foregroundStyle(Polar.meter)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .accessibilityAddTraits(.updatesFrequently)
            Spacer(minLength: 8)
            Button("All") {
                session.selectedFixtureIDs = Set(available)
            }
            .disabled(selectedCount == available.count)
            .help("Select every light in \(currentRoom.name)")
            Button("None") {
                session.selectedFixtureIDs = []
            }
            // A selection whose lights all left the room is kept on purpose
            // (see RoomWorkspaceSelection.reconciled); None still clears it.
            .disabled(session.selectedFixtureIDs.isEmpty)
            .help("Deselect every light")
            Button("Invert") {
                session.selectedFixtureIDs = RoomWorkspaceSelection.inverted(
                    selected: session.selectedFixtureIDs,
                    available: available
                )
            }
            .help("Select the lights that are not selected, and deselect the rest")
        }
        .buttonStyle(PolarButtonStyle(kind: .quiet, compact: true))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Selection")
    }

    private func lightChecklist(scrolls: Bool) -> some View {
        RoomLightChecklist(
            lights: lights,
            selection: selection,
            scrolls: scrolls
        )
    }

    /// Every light in the room has stopped answering, which on a LAN-only
    /// app means the network is gone rather than one fixture.
    private var isOffline: Bool {
        !manager.isDemoMode && lights.count > 1 && lights.allSatisfy(\.isStale)
    }

    private var selectionInspector: some View {
        let targets = lights.filter { session.selectedFixtureIDs.contains($0.id) }
        return RoomSelectionInspector(
            room: currentRoom,
            targets: targets,
            compose: { session.showingComposer = true },
            edit: { session.editorDeviceID = $0 }
        )
        .id(targets.map(\.id).sorted().joined(separator: "|"))
    }

    private func reconcileSelection(forceAll: Bool = false) {
        let available = lights.map(\.id)
        if forceAll {
            session.selectedFixtureIDs = Set(available)
        } else {
            session.selectedFixtureIDs = RoomWorkspaceSelection.reconciled(
                selected: session.selectedFixtureIDs,
                available: available
            )
        }
    }
}

struct DirectionARoomField: View {
    @EnvironmentObject private var manager: LightManager
    let room: Room
    let lights: [LightDevice]
    @Binding var selection: Set<String>
    /// Opens a light's page (double-click on its orb). Nil where the field
    /// is only a picker, as in Add lights.
    var openLight: ((String) -> Void)? = nil
    @State private var dragOffsets: [String: CGSize] = [:]
    /// The drag-box in progress, in the field's coordinate space.
    @State private var marqueeStart: CGPoint? = nil
    @State private var marqueeEnd: CGPoint? = nil
    /// The selection when the drag-box began, which an extending box adds to.
    @State private var marqueeBase: Set<String> = []
    @State private var marqueeMode: RoomWorkspaceSelection.MarqueeMode = .replace

    private static let coordinateSpaceName = "DirectionARoomField"

    var body: some View {
        GeometryReader { geometry in
            let compactWidth = geometry.size.width < 520
            let condensed = compactWidth || geometry.size.height < 420
            let horizontalInset: CGFloat = compactWidth ? 34 : 54
            let verticalInset: CGFloat = condensed ? 42 : 46
            ZStack {
                stageFloor(size: geometry.size, horizontalInset: horizontalInset,
                           verticalInset: verticalInset, compact: compactWidth, condensed: condensed)
                roomGrid
                    .clipShape(RoundedRectangle(cornerRadius: Polar.radiusStage, style: .continuous))
                    .allowsHitTesting(false)
                spatialFieldWash(in: geometry.size, horizontalInset: horizontalInset, verticalInset: verticalInset)
                    .clipShape(RoundedRectangle(cornerRadius: Polar.radiusStage, style: .continuous))
                RoundedRectangle(cornerRadius: Polar.radiusStage, style: .continuous)
                    .stroke(Polar.wall, lineWidth: 1)
                    .allowsHitTesting(false)
                roomDetails
                    .allowsHitTesting(false)

                ForEach(lights.indices, id: \.self) { index in
                    let light = lights[index]
                    let anchor = canvasAnchor(for: light, index: index)
                    let offset = dragOffsets[light.id] ?? .zero
                    let center = nodeCenter(for: light, index: index, size: geometry.size,
                                            horizontalInset: horizontalInset, verticalInset: verticalInset)
                    FixtureCanvasNode(
                        light: light,
                        segmentProfile: manager.segmentProfile(for: light),
                        activeSegmentState: manager.activeSegmentState(for: light.id),
                        selected: selection.contains(light.id),
                        status: RoomCanvasStatus.resolve([light], manager: manager),
                        statusDetail: manager.externalChanges[light.id]?.differenceSummary,
                        compact: compactWidth,
                        condensed: condensed,
                        silhouette: LightPageModel.resolve(light).silhouette,
                        select: { toggle(light.id) },
                        open: openLight.map { handler -> () -> Void in { handler(light.id) } }
                    )
                    .frame(width: nodeWidth(for: light, compact: compactWidth),
                           height: Self.nodeHeight(condensed: condensed))
                    .position(x: center.x + offset.width, y: center.y + offset.height)
                    .gesture(
                        DragGesture(minimumDistance: 8)
                            .onChanged { value in dragOffsets[light.id] = value.translation }
                            .onEnded { value in
                                let x = anchor.x + Double(
                                    value.translation.width
                                        / max(1, geometry.size.width - horizontalInset * 2)
                                )
                                let y = anchor.y + Double(
                                    value.translation.height
                                        / max(1, geometry.size.height - verticalInset * 2)
                                )
                                manager.setPlanAnchor(PlanAnchor(x: x, y: y), for: light.id, in: room.id)
                                dragOffsets[light.id] = nil
                            }
                    )
                    .accessibilityAction(named: "Move left") { move(light, index: index, dx: -0.08, dy: 0) }
                    .accessibilityAction(named: "Move right") { move(light, index: index, dx: 0.08, dy: 0) }
                    .accessibilityAction(named: "Move up") { move(light, index: index, dx: 0, dy: -0.08) }
                    .accessibilityAction(named: "Move down") { move(light, index: index, dx: 0, dy: 0.08) }
                }

                if let box = marqueeBox {
                    Rectangle()
                        .fill(Polar.accent.opacity(0.12))
                        .overlay(Rectangle().strokeBorder(Polar.accent.opacity(0.85),
                                                          style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
                        .frame(width: box.width, height: box.height)
                        .position(x: box.midX, y: box.midY)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .coordinateSpace(name: Self.coordinateSpaceName)
        }
        .frame(minHeight: 220)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(room.name) fixture canvas")
    }

    /// The room's floor. On macOS a drag that starts on empty floor draws a
    /// selection box; drags that start on a light still move that light,
    /// because the lights sit above the floor and take the gesture first.
    /// iOS leaves it out: in the narrow layout the field sits inside a
    /// scroll view, and a floor drag there has to scroll the page.
    @ViewBuilder
    private func stageFloor(size: CGSize, horizontalInset: CGFloat, verticalInset: CGFloat,
                            compact: Bool, condensed: Bool) -> some View {
        let floor = RoundedRectangle(cornerRadius: Polar.radiusStage, style: .continuous)
            .fill(Polar.stage)
        #if os(macOS)
        floor.gesture(
            DragGesture(minimumDistance: 4, coordinateSpace: .named(Self.coordinateSpaceName))
                .onChanged { value in
                    if marqueeStart == nil {
                        let modifiers = NSEvent.modifierFlags
                        marqueeMode = modifiers.contains(.shift) || modifiers.contains(.command)
                            ? .extend : .replace
                        marqueeBase = selection
                        marqueeStart = value.startLocation
                    }
                    marqueeEnd = value.location
                    updateMarqueeSelection(size: size, horizontalInset: horizontalInset,
                                           verticalInset: verticalInset,
                                           compact: compact, condensed: condensed)
                }
                .onEnded { _ in
                    marqueeStart = nil
                    marqueeEnd = nil
                }
        )
        #else
        floor
        #endif
    }

    private var marqueeBox: CGRect? {
        guard let start = marqueeStart, let end = marqueeEnd else { return nil }
        return CGRect(x: min(start.x, end.x), y: min(start.y, end.y),
                      width: abs(end.x - start.x), height: abs(end.y - start.y))
    }

    private func updateMarqueeSelection(size: CGSize, horizontalInset: CGFloat, verticalInset: CGFloat,
                                        compact: Bool, condensed: Bool) {
        guard let box = marqueeBox else { return }
        var targets: [String: CGRect] = [:]
        for (index, light) in lights.enumerated() {
            let center = nodeCenter(for: light, index: index, size: size,
                                    horizontalInset: horizontalInset, verticalInset: verticalInset)
            // The node's frame, trimmed at the sides to roughly where the orb
            // and its name are drawn, since the frame is wider than its label.
            let width = nodeWidth(for: light, compact: compact) * 0.75
            let height = Self.nodeHeight(condensed: condensed)
            targets[light.id] = CGRect(x: center.x - width / 2, y: center.y - height / 2,
                                       width: width, height: height)
        }
        let caught = RoomWorkspaceSelection.marquee(
            box,
            targets: targets,
            base: marqueeBase,
            mode: marqueeMode
        )
        // Only publish real changes: every change rebuilds the inspector.
        if caught != selection { selection = caught }
    }

    private static func nodeHeight(condensed: Bool) -> CGFloat { condensed ? 92 : 118 }

    /// Where a light's node is drawn, before any drag in progress.
    private func nodeCenter(for light: LightDevice, index: Int, size: CGSize,
                            horizontalInset: CGFloat, verticalInset: CGFloat) -> CGPoint {
        let anchor = canvasAnchor(for: light, index: index)
        return CGPoint(
            x: horizontalInset + (size.width - horizontalInset * 2) * anchor.x,
            y: verticalInset + (size.height - verticalInset * 2) * anchor.y
        )
    }

    private func spatialFieldWash(in size: CGSize, horizontalInset: CGFloat, verticalInset: CGFloat) -> some View {
        let radius = max(110, min(size.width, size.height) * 0.56)
        return ZStack {
            ForEach(lights.indices, id: \.self) { index in
                let light = lights[index]
                if light.isOn && !light.isStale {
                    let anchor = canvasAnchor(for: light, index: index)
                    let offset = dragOffsets[light.id] ?? .zero
                    let center = CGPoint(
                        x: horizontalInset + (size.width - horizontalInset * 2) * anchor.x + offset.width,
                        y: verticalInset + (size.height - verticalInset * 2) * anchor.y + offset.height
                    )
                    let activeSeg = manager.activeSegmentState(for: light.id)
                    let poweredColors: [Color] = {
                        guard let seg = activeSeg else { return [] }
                        let lit = seg.poweredSegments.compactMap { seg.colors.indices.contains($0) ? seg.colors[$0].litColor : nil }
                        return lit
                    }()
                    let primaryColor = poweredColors.first ?? light.color
                    let secondaryColor = poweredColors.count > 1 ? poweredColors[poweredColors.count / 2] : primaryColor
                    Circle()
                        .fill(
                            RadialGradient(
                                colors: [
                                    primaryColor.opacity(0.30 * max(0.25, light.brightness)),
                                    secondaryColor.opacity(0.12 * max(0.25, light.brightness)),
                                    Color.clear
                                ],
                                center: .center,
                                startRadius: 6,
                                endRadius: radius
                            )
                        )
                        .frame(width: radius * 2, height: radius * 2)
                        .position(center)
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var roomGrid: some View {
        GeometryReader { geometry in
            Path { path in
                var x: CGFloat = 32
                while x < geometry.size.width {
                    path.move(to: CGPoint(x: x, y: 0))
                    path.addLine(to: CGPoint(x: x, y: geometry.size.height))
                    x += 32
                }
                var y: CGFloat = 32
                while y < geometry.size.height {
                    path.move(to: CGPoint(x: 0, y: y))
                    path.addLine(to: CGPoint(x: geometry.size.width, y: y))
                    y += 32
                }
            }
            .stroke(Polar.wall.opacity(0.55), lineWidth: 0.5)
        }
        .accessibilityHidden(true)
    }

    private var roomDetails: some View {
        let isLiveMusic = manager.activeEffects[.room(room.id)] == "music-pulse"
        let snapshot = manager.musicModeController.latestSnapshot
        return VStack {
            HStack {
                Text(room.name.uppercased())
                    .font(.polarCaption)
                    .tracking(1.2)
                    .foregroundStyle(Polar.meter.opacity(0.7))
                Spacer()
                if isLiveMusic {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(Lumen.ember)
                            .frame(width: 6, height: 6)
                            .scaleEffect(1.0 + 0.35 * min(1, max(0, snapshot.pulse)))
                        Text(snapshot.tempo > 0
                             ? "LIVE · \(Int(snapshot.tempo.rounded())) BPM · \(snapshot.metre)/4"
                             : "LIVE AUDIO")
                            .font(LumenType.readout(size: 9, weight: .semibold))
                            .foregroundStyle(Lumen.graphite)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Lumen.canvas.opacity(0.9), in: Capsule())
                    .overlay(Capsule().stroke(Lumen.ember.opacity(0.45), lineWidth: 1))
                }
            }
            Spacer()
        }
        .padding(18)
        .accessibilityHidden(true)
    }

    private func nodeWidth(for light: LightDevice, compact: Bool) -> CGFloat {
        if compact {
            switch manager.themeCapability(for: light) {
            case .segments, .matrix, .panels: return 84
            case .solid: return 72
            }
        }
        switch manager.themeCapability(for: light) {
        case .segments: return 132
        case .matrix, .panels: return 112
        case .solid: return 104
        }
    }

    private func toggle(_ id: String) {
        if selection.contains(id) { selection.remove(id) }
        else { selection.insert(id) }
    }

    private func canvasAnchor(for light: LightDevice, index: Int) -> PlanAnchor {
        if let stored = room.fixtureAnchors[light.id] { return stored }
        let defaults = PlanLayout.defaultAnchors(count: lights.count)
        return defaults.indices.contains(index) ? defaults[index] : PlanAnchor(x: 0.5, y: 0.5)
    }

    private func move(_ light: LightDevice, index: Int, dx: Double, dy: Double) {
        let anchor = canvasAnchor(for: light, index: index)
        manager.setPlanAnchor(PlanAnchor(x: anchor.x + dx, y: anchor.y + dy),
                              for: light.id, in: room.id)
    }
}

private struct FixtureCanvasNode: View {
    @ObservedObject var light: LightDevice
    let segmentProfile: GoveeSegmentProfile?
    let activeSegmentState: GoveeSegmentState?
    let selected: Bool
    let status: RoomCanvasStatus
    /// What an outside change altered, when the status is Changed elsewhere.
    var statusDetail: String? = nil
    let compact: Bool
    let condensed: Bool
    var silhouette: OrbSilhouette = .bulb
    let select: () -> Void
    var open: (() -> Void)? = nil

    private var orbSize: CGFloat { compact ? 30 : (condensed ? 34 : 42) }

    var body: some View {
        VStack(spacing: 4) {
            ZStack(alignment: .topTrailing) {
                GlowingOrb(color: primaryGlowColor, level: light.brightness, isOn: light.isOn,
                           silhouette: silhouette, size: orbSize, selected: selected,
                           stale: light.isStale)
                if status != .confirmed {
                    Image(systemName: status.symbol)
                        .font(.system(size: condensed ? 9 : 11, weight: .bold))
                        .foregroundStyle(status.color)
                        .padding(3)
                        .background(Polar.desk, in: Circle())
                        .offset(x: 4, y: -4)
                }
            }
            .frame(height: orbSize + 18)
            segmentBadge
            Text(light.label)
                .font(.polarUI(compact ? 12 : 13, weight: .semibold))
                .foregroundStyle(Polar.chalk)
                .lineLimit(compact ? 2 : 1)
                .multilineTextAlignment(.center)
                .minimumScaleFactor(0.82)
                .shadow(color: Polar.stage, radius: 3)
            Text(light.isOn ? status.title : "Off · \(status.title)")
                .font(.polarMono(12, weight: .medium))
                .foregroundStyle(light.isOn ? status.color : Polar.meter)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 4)
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { open?() }
        .onTapGesture(count: 1, perform: select)
        .help(helpText)
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(light.label)
        .accessibilityValue("\(selected ? "Selected, " : "")\(statusText), \(light.isOn ? "on" : "off"), \(Int(light.brightness * 100)) percent")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityAction(.default, select)
        .accessibilityAction(named: "Open light page") { open?() }
    }

    /// The status as VoiceOver reads it, with what changed when it applies.
    private var statusText: String {
        guard let statusDetail else { return status.title }
        return "\(status.title): \(statusDetail)"
    }

    private var helpText: String {
        let base = open == nil ? light.label : "\(light.label) — double-click to open its page"
        guard let statusDetail else { return base }
        return "\(base)\n\(status.title): \(statusDetail)"
    }

    private var primaryGlowColor: Color {
        if let state = activeSegmentState,
           let firstOn = state.poweredSegments.first,
           state.colors.indices.contains(firstOn) {
            return state.colors[firstOn].litColor
        }
        return light.color
    }

    @ViewBuilder
    private var segmentBadge: some View {
        if light.isOn, let state = activeSegmentState, !state.colors.isEmpty {
            if let profile = segmentProfile, profile.limitsSimultaneousZones {
                HStack(spacing: 3) {
                    ForEach(0..<min(3, state.colors.count), id: \.self) { index in
                        let seg = state.colors[index]
                        Capsule()
                            .fill(seg.isOn ? seg.litColor : Lumen.graphite.opacity(0.22))
                            .frame(width: compact ? 10 : 14, height: 4)
                    }
                }
                .accessibilityHidden(true)
            } else {
                SegmentMiniStripView(colors: state.colors.map { $0.isOn ? $0.litColor : Polar.raised })
                    .frame(width: compact ? 44 : 64, height: 4)
            }
        }
    }

}

/// The room's lights by name, each with a checkbox, so a light can be picked
/// without finding its orb. It sits outside `RoomSelectionInspector`, which is
/// rebuilt whenever the selection changes; inside it, every tick would throw
/// the list's scroll position away.
private struct RoomLightChecklist: View {
    let lights: [LightDevice]
    @Binding var selection: Set<String>
    /// In the wide layout the list scrolls within a capped height; in the
    /// narrow one it lies inside the page's own scroll view.
    let scrolls: Bool

    private static let rowHeight: CGFloat = 32
    private static let maximumListHeight: CGFloat = 232

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            PolarSectionLabel("Lights in room")
                .padding(.horizontal, 18)
            if scrolls {
                ScrollView { rows }
                    .frame(height: min(CGFloat(lights.count) * Self.rowHeight, Self.maximumListHeight))
            } else {
                rows
            }
        }
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Lumen.floor.opacity(0.66))
        .overlay(alignment: .bottom) { Rectangle().fill(Lumen.rule).frame(height: 1) }
    }

    private var rows: some View {
        VStack(spacing: 0) {
            ForEach(lights) { light in
                RoomLightChecklistRow(
                    light: light,
                    isSelected: Binding(
                        get: { selection.contains(light.id) },
                        set: { included in
                            if included { selection.insert(light.id) } else { selection.remove(light.id) }
                        }
                    )
                )
                .frame(height: Self.rowHeight)
            }
        }
        .padding(.horizontal, 12)
    }
}

private struct RoomLightChecklistRow: View {
    @ObservedObject var light: LightDevice
    @Binding var isSelected: Bool

    var body: some View {
        HStack(spacing: 10) {
            PolarCheckbox(isOn: $isSelected, label: light.label)
            Circle()
                .fill(light.isOn && !light.isStale ? light.color : Polar.raised)
                .overlay(Circle().stroke(Polar.rule, lineWidth: 1))
                .frame(width: 10, height: 10)
                .accessibilityHidden(true)
            Text(light.label)
                .font(LumenType.body(size: 13, weight: isSelected ? .semibold : .regular))
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 6)
            Text(light.isStale ? "Not answering" : (light.isOn ? "\(Int(light.brightness * 100))%" : "Off"))
                .font(.polarMono(11))
                .foregroundStyle(Polar.meter)
                .lineLimit(1)
        }
        .padding(.horizontal, 6)
        .frame(maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(isSelected ? Lumen.ember.opacity(0.10) : Color.clear)
        )
        // The whole row toggles, not only the 18-point box.
        .contentShape(Rectangle())
        .onTapGesture { isSelected.toggle() }
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityLabel(light.label)
        .accessibilityValue(isSelected ? "Selected" : "Not selected")
        .accessibilityAction(.default) { isSelected.toggle() }
    }
}

private struct RoomSelectionInspector: View {
    @EnvironmentObject private var manager: LightManager
    let room: Room
    let targets: [LightDevice]
    let compose: () -> Void
    let edit: (String) -> Void
    @StateObject private var output: RoomOutputState
    @State private var renamingFixtureID: String? = nil
    @State private var renamedFixtureName: String = ""

    init(room: Room, targets: [LightDevice], compose: @escaping () -> Void,
         edit: @escaping (String) -> Void) {
        self.room = room
        self.targets = targets
        self.compose = compose
        self.edit = edit
        _output = StateObject(wrappedValue: RoomOutputState(lights: targets))
    }

    private var ids: Set<String> { Set(targets.map(\.id)) }
    private var averageBrightness: Double { RoomOutputState.level(of: targets) }
    private var averageKelvin: Double { RoomOutputState.kelvin(of: targets) }
    private var brightnessValueLabel: String {
        let value = "\(Int(averageBrightness * 100))%"
        return RoomOutputState.hasMixedBrightness(targets) ? "Mixed · \(value) average" : value
    }
    private var kelvinValueLabel: String {
        let value = "\(Int(averageKelvin)) K"
        return RoomOutputState.hasMixedKelvin(targets) ? "Mixed · \(value) average" : value
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 7) {
                    Text("Selection")
                        .font(LumenType.instrumentLabel(size: 10))
                        .tracking(1.2)
                        .foregroundStyle(Lumen.meter)
                    Text(selectionTitle)
                        .font(LumenType.display(size: 23, weight: .bold))
                    RoomCanvasStatusBadge(
                        status: RoomCanvasStatus.resolve(targets, manager: manager),
                        compact: true
                    )
                }

                if targets.isEmpty {
                    Text("Select one or more fixtures on the canvas to control them.")
                        .font(LumenType.body(size: 13))
                        .foregroundStyle(Lumen.meter)
                } else {
                    ExternalChangeNotice(deviceIDs: ids)

                    HStack(spacing: 9) {
                        Button("On") { manager.setPower(deviceIDs: ids, on: true) }
                            .buttonStyle(.borderedProminent)
                            .tint(Lumen.ember)
                        Button("Off") { manager.setPower(deviceIDs: ids, on: false) }
                            .buttonStyle(.bordered)
                    }

                    inspectorSlider(
                        title: "Brightness",
                        value: Binding(
                            get: { averageBrightness },
                            set: { manager.setBrightness(deviceIDs: ids, value: $0) }
                        ),
                        range: 0.01...1,
                        valueLabel: brightnessValueLabel
                    )

                    inspectorSlider(
                        title: "White point",
                        value: Binding(
                            get: { averageKelvin },
                            set: { manager.setKelvin(deviceIDs: ids, kelvin: Int($0)) }
                        ),
                        range: 2500...9000,
                        step: 100,
                        valueLabel: kelvinValueLabel
                    )

                    HStack {
                        Text("Output colour")
                            .font(LumenType.body(size: 13, weight: .semibold))
                        Spacer()
                        ColorPicker("Output colour", selection: Binding(
                            get: { targets.first?.color ?? .white },
                            set: { manager.setColor(deviceIDs: ids, color: $0) }
                        ), supportsOpacity: false)
                        .polarColorWell(targets.first?.color ?? .white, width: 44, height: 24)
                        .accessibilityLabel("Output colour")
                    }

                    if targets.count == 1, let device = targets.first {
                        Button { edit(device.id) } label: {
                            Label(hasSpatialEditor(device) ? "Open light page · \(capabilityObject(device))" : "Open light page",
                                  systemImage: "arrow.up.right.square")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(PolarButtonStyle(kind: .prominent))
                        .help("Open this light's own page (⌘↩)")
                    }

                    uplighterZoneControls

                    capabilityDetail

                    Button(action: compose) {
                        Label("Compose a Look", systemImage: "paintpalette.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Lumen.ember)
                }
            }
            .padding(18)
        }
        .background(Lumen.floor.opacity(0.66))
        .alert("Rename fixture", isPresented: Binding(
            get: { renamingFixtureID != nil },
            set: { if !$0 { renamingFixtureID = nil } }
        )) {
            TextField("Fixture name", text: $renamedFixtureName)
            Button("Cancel", role: .cancel) { renamingFixtureID = nil }
            Button("Save") {
                if let renamingFixtureID {
                    manager.setCustomName(renamingFixtureID, name: renamedFixtureName)
                }
                renamingFixtureID = nil
            }
        } message: {
            Text("Leave the field empty to return to the name reported by the fixture.")
        }
    }

    private var selectionTitle: String {
        switch targets.count {
        case 0: return "Nothing selected"
        case 1: return targets[0].label
        default: return "\(targets.count) fixtures"
        }
    }

    private func inspectorSlider(
        title: String,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        step: Double? = nil,
        valueLabel: String
    ) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text(title).font(LumenType.body(size: 13, weight: .semibold))
                Spacer()
                Text(valueLabel).font(LumenType.readout(size: 12))
            }
            if let step {
                Slider(value: value, in: range, step: step)
            } else {
                Slider(value: value, in: range)
            }
        }
    }

    @ViewBuilder
    private var uplighterZoneControls: some View {
        if targets.count == 1,
           let device = targets.first,
           let profile = manager.segmentProfile(for: device),
           profile.layout == .lamp,
           profile.limitsSimultaneousZones {
            let state = profile.enforcingZoneLimit(manager.segmentState(for: device))
            let zoneLimit = profile.simultaneousZoneLimit ?? 2
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Lamp zones")
                        .font(LumenType.instrumentLabel(size: 10))
                        .tracking(1)
                        .foregroundStyle(Lumen.meter)
                    Spacer()
                    Text("\(state.poweredCount) of \(state.segmentCount) lit (max \(zoneLimit))")
                        .font(LumenType.readout(size: 11))
                        .foregroundStyle(Lumen.meter)
                }

                if !profile.zoneCombinations.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(Array(profile.zoneCombinations.enumerated()), id: \.offset) { _, zones in
                                let isCurrent = state.poweredSegments == zones
                                let title = zones.map { profile.zoneShortName($0) }.joined(separator: " + ")
                                Button(title) {
                                    var next = state
                                    next.setPoweredSegments(zones)
                                    manager.applySegments(device, state: next)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .tint(isCurrent ? Lumen.ember : nil)
                            }
                            ForEach(0..<min(profile.zoneNames.count, state.segmentCount), id: \.self) { zone in
                                let isCurrent = state.poweredSegments == [zone]
                                Button("\(profile.zoneShortName(zone)) only") {
                                    var next = state
                                    next.setPoweredSegments([zone])
                                    manager.applySegments(device, state: next)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .tint(isCurrent ? Lumen.ember : nil)
                            }
                        }
                    }
                }

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(GoveeSegmentPreset.uplighterBuiltIns) { preset in
                            Button(preset.name) {
                                var next = state
                                let powered = preset.poweredZones ?? state.poweredSegments
                                next.colors = preset.colors(for: state.segmentCount)
                                next.setPoweredSegments(powered)
                                manager.applySegments(device, state: next)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    }
                }

                ForEach(0..<min(profile.zoneNames.count, state.segmentCount), id: \.self) { index in
                    let segment = state.colors[index]
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 8) {
                            Circle()
                                .fill(segment.isOn ? segment.litColor : segment.color.opacity(0.25))
                                .frame(width: 12, height: 12)
                            Text(profile.zoneName(index))
                                .font(LumenType.body(size: 12, weight: .semibold))
                                .foregroundStyle(segment.isOn ? Lumen.graphite : Lumen.meter)
                            Spacer()
                            ColorPicker("", selection: Binding(
                                get: { segment.color },
                                set: { newColor in
                                    var next = state
                                    next.colors[index] = GoveeSegmentColor(
                                        color: newColor,
                                        brightness: segment.brightness,
                                        isOn: segment.isOn
                                    )
                                    manager.applySegments(device, state: next)
                                }
                            ), supportsOpacity: false)
                            .labelsHidden()
                            .accessibilityLabel("\(profile.zoneName(index)) colour")

                            Toggle("", isOn: Binding(
                                get: { segment.isOn },
                                set: { isOn in
                                    var next = state
                                    let keeping = isOn
                                        ? ([index] + state.poweredSegments.filter { $0 != index })
                                        : state.poweredSegments.filter { $0 != index }
                                    next.setPower(isOn, at: index)
                                    next = profile.enforcingZoneLimit(next, keeping: keeping)
                                    manager.applySegments(device, state: next)
                                }
                            ))
                            .toggleStyle(.switch)
                            .labelsHidden()
                            .controlSize(.small)
                            .accessibilityLabel("\(profile.zoneName(index)) power")
                        }

                        HStack(spacing: 8) {
                            Slider(
                                value: Binding(
                                    get: { segment.brightness },
                                    set: { newBrightness in
                                        var next = state
                                        next.colors[index].brightness = newBrightness
                                        manager.applySegments(device, state: next)
                                    }
                                ),
                                in: 0.05...1.0
                            )
                            .controlSize(.small)
                            .accessibilityLabel("\(profile.zoneName(index)) brightness")
                            Text("\(Int((segment.brightness * 100).rounded()))%")
                                .font(LumenType.readout(size: 11))
                                .foregroundStyle(Lumen.meter)
                                .frame(width: 34, alignment: .trailing)
                        }
                    }
                    .padding(8)
                    .background(Lumen.floor.opacity(0.75), in: RoundedRectangle(cornerRadius: 8))
                }
            }
            .padding(12)
            .background(Lumen.canvas.opacity(0.8), in: RoundedRectangle(cornerRadius: 10))
        }
    }

    @ViewBuilder
    private var capabilityDetail: some View {
        if targets.count == 1, let device = targets.first {
            VStack(alignment: .leading, spacing: 8) {
                Text("Fixture capability")
                    .font(LumenType.instrumentLabel(size: 10))
                    .tracking(1)
                    .foregroundStyle(Lumen.meter)
                Text(capabilityName(device))
                    .font(LumenType.body(size: 13, weight: .semibold))
                Text(capabilitySummary(device))
                    .font(LumenType.body(size: 12))
                    .foregroundStyle(Lumen.meter)
                HStack(spacing: 8) {
                    Button("Rename fixture") {
                        renamedFixtureName = device.label
                        renamingFixtureID = device.id
                    }
                    .buttonStyle(.bordered)

                }
            }
            .padding(12)
            .background(Lumen.canvas.opacity(0.8), in: RoundedRectangle(cornerRadius: 10))
        }
    }

    private func capabilityName(_ device: LightDevice) -> String {
        if let profile = manager.segmentProfile(for: device), profile.layout == .lamp {
            if let limit = profile.simultaneousZoneLimit {
                return "\(profile.defaultSegmentCount) lamp zones · up to \(limit) lit"
            }
            return "\(profile.defaultSegmentCount) lamp zones"
        }
        switch manager.themeCapability(for: device) {
        case .solid: return "Single colour · \(device.brand.displayName)"
        case .segments(let count, let gradient, _):
            return "\(count) segments · \(gradient ? "gradient" : "discrete")"
        case .matrix(_, let width, let height): return "\(width) × \(height) matrix"
        case .panels(let count): return "\(count) panels"
        }
    }

    private func capabilitySummary(_ device: LightDevice) -> String {
        switch manager.themeCapability(for: device) {
        case .solid: return "Holds one point from a room palette."
        case .segments(_, _, let limit):
            if let limit { return "Carries spatial colour with up to \(limit) active zones." }
            return "Carries the room palette along its length."
        case .matrix: return "Carries the room palette across addressable zones."
        case .panels: return "Carries the room palette across the wall layout."
        }
    }

    private func hasSpatialEditor(_ device: LightDevice) -> Bool {
        if device.brand == .nanoleaf || device.isLIFXLuna { return true }
        return manager.segmentStudioProfile(for: device) != nil
    }

    private func capabilityObject(_ device: LightDevice) -> String {
        if device.brand == .nanoleaf { return "panels" }
        if device.isLIFXLuna { return "matrix" }
        if let profile = manager.segmentProfile(for: device) {
            return "\(profile.editorUnitName)s"
        }
        return "segments"
    }
}

// MARK: - Looks

struct RoomLookTemplate: Identifiable {
    let id: String
    let name: String
    let themeID: String
    let symbol: String

    static let everyday: [RoomLookTemplate] = [
        .init(id: "evening", name: "Evening", themeID: "wind-down", symbol: "sunset.fill"),
        .init(id: "reading", name: "Reading", themeID: "reading-nook", symbol: "book.closed.fill"),
        .init(id: "movie", name: "Movie", themeID: "moon-garden", symbol: "film.fill"),
        .init(id: "bright", name: "Bright", themeID: "kitchen-noon", symbol: "sun.max.fill")
    ]
}

private struct LookShelf: View {
    @EnvironmentObject private var manager: LightManager
    let room: Room
    let compose: () -> Void
    @State private var renamingLookID: UUID? = nil
    @State private var renamedLookName: String = ""

    private var ids: Set<String> { Set(room.lightIDs) }
    private var roomLooks: [LightingScene] {
        manager.scenes.filter { !Set($0.snapshots.keys).isDisjoint(with: ids) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text("Looks")
                    .font(LumenType.display(size: 18, weight: .bold))
                Text("Immediate room compositions")
                    .font(LumenType.body(size: 11))
                    .foregroundStyle(Lumen.meter)
                Spacer()
                Button(action: compose) {
                    Label("Compose", systemImage: "paintpalette")
                }
                .buttonStyle(.bordered)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 9) {
                    Menu {
                        LightingThemeCategoryMenuContent { theme in
                            _ = manager.startLookPreview(
                                theme, deviceIDs: ids, in: .room(room.id), transitionDuration: 1.2
                            )
                        }
                    } label: {
                        Label("Color themes", systemImage: "swatchpalette")
                    }
                    .buttonStyle(RoomLookButtonStyle())
                    .help("Preview a theme on the room without saving a Look")
                    ForEach(RoomLookTemplate.everyday) { template in
                        Button {
                            guard let theme = LightingCatalog.theme(withID: template.themeID) else { return }
                            manager.applyTheme(theme, deviceIDs: ids, in: .room(room.id))
                        } label: {
                            Label(template.name, systemImage: template.symbol)
                        }
                        .buttonStyle(RoomLookButtonStyle())
                    }

                    ForEach(roomLooks) { look in
                        Button {
                            manager.applyLook(look, deviceIDs: ids)
                        } label: {
                            HStack(spacing: 8) {
                                LookMiniPalette(look: look)
                                Text(look.name).lineLimit(1)
                            }
                        }
                        .buttonStyle(RoomLookButtonStyle())
                        .contextMenu {
                            Button("Rename Look") {
                                renamedLookName = look.name
                                renamingLookID = look.id
                            }
                            Button("Duplicate Look") { manager.duplicateLook(look.id) }
                            Button("Delete Look", role: .destructive) {
                                manager.deleteScene(look.id)
                            }
                        }
                    }

                    Button {
                        NotificationCenter.default.post(name: .lumenSaveCurrentLook, object: nil)
                    } label: {
                        Label("Save current", systemImage: "plus")
                    }
                    .buttonStyle(RoomLookButtonStyle(emphasized: true))
                }
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .background(Lumen.deck)
        .overlay(alignment: .top) { Rectangle().fill(Lumen.rule).frame(height: 1) }
        .alert("Rename Look", isPresented: Binding(
            get: { renamingLookID != nil },
            set: { if !$0 { renamingLookID = nil } }
        )) {
            TextField("Look name", text: $renamedLookName)
            Button("Cancel", role: .cancel) { renamingLookID = nil }
            Button("Rename") {
                guard let renamingLookID else { return }
                manager.renameScene(renamingLookID, to: renamedLookName)
                self.renamingLookID = nil
            }
            .disabled(renamedLookName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        } message: {
            Text("The new name appears on every room shelf where this Look is available.")
        }
    }
}

private struct RoomLookButtonStyle: ButtonStyle {
    var emphasized = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(LumenType.body(size: 12, weight: .semibold))
            .foregroundStyle(emphasized ? Lumen.canvas : Lumen.graphite)
            .padding(.horizontal, 13)
            .frame(height: 38)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(emphasized
                          ? Lumen.ember.opacity(configuration.isPressed ? 0.76 : 1)
                          : Lumen.floor.opacity(configuration.isPressed ? 0.7 : 1))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .stroke(emphasized ? Color.clear : Lumen.rule, lineWidth: 1)
            )
    }
}

private struct LookMiniPalette: View {
    let look: LightingScene

    private var snapshots: [DeviceSnapshot] {
        Array(look.snapshots.values).prefix(4).map { $0 }
    }

    var body: some View {
        HStack(spacing: 2) {
            ForEach(snapshots.indices, id: \.self) { index in
                let snapshot = snapshots[index]
                Circle()
                    .fill(snapshot.isOn
                          ? Color(hue: snapshot.hue, saturation: snapshot.saturation,
                                  brightness: max(0.08, snapshot.brightness))
                          : Lumen.graphite.opacity(0.18))
                    .frame(width: 10, height: 10)
            }
        }
        .accessibilityHidden(true)
    }
}

// MARK: - Shared Room Canvas support

/// A room aggregate observes its fixtures directly because discovery and
/// command reconciliation publish through `LightDevice`, not through the
/// room collection on `LightManager`.
final class RoomOutputState: ObservableObject {
    private var observation: AnyCancellable?

    init(lights: [LightDevice]) {
        observation = Publishers.MergeMany(lights.map(\.objectWillChange)).sink { [weak self] _ in
            self?.objectWillChange.send()
        }
    }

    static func level(of lights: [LightDevice]) -> Double {
        lights.isEmpty ? 0 : lights.reduce(0) { $0 + $1.brightness } / Double(lights.count)
    }

    static func kelvin(of lights: [LightDevice]) -> Double {
        guard !lights.isEmpty else { return 3_500 }
        return Double(lights.reduce(0) { $0 + $1.kelvin }) / Double(lights.count)
    }

    static func hasMixedBrightness(_ lights: [LightDevice], tolerance: Double = 0.005) -> Bool {
        guard let first = lights.first?.brightness else { return false }
        return lights.dropFirst().contains { abs($0.brightness - first) > tolerance }
    }

    static func hasMixedKelvin(_ lights: [LightDevice], tolerance: Int = 50) -> Bool {
        guard let first = lights.first?.kelvin else { return false }
        return lights.dropFirst().contains { abs($0.kelvin - first) > tolerance }
    }
}

private struct RoomCanvasCommandToast: View {
    let message: String
    var undoAction: (() -> Void)?
    let dismiss: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(Lumen.fail)
            Text(message)
                .font(LumenType.body(size: 12, weight: .semibold))
                .lineLimit(3)
            Spacer(minLength: 0)
            if let undoAction {
                Button("Undo", action: undoAction)
                    .buttonStyle(.bordered)
            }
            Button(action: dismiss) { Image(systemName: "xmark") }
                .buttonStyle(.plain)
                .accessibilityLabel("Dismiss")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .frame(maxWidth: 440)
        .background(Lumen.floor, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Lumen.fail.opacity(0.45), lineWidth: 1))
        .shadow(color: Lumen.graphite.opacity(0.14), radius: 14, y: 6)
    }
}
