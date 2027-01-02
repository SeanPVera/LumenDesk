import SwiftUI
import Combine
import Foundation
import UniformTypeIdentifiers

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
                PolarToolRow(spacing: 8) {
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
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var columns: NavigationSplitViewVisibility = .automatic
    /// Whether the window has space for the room list beside an open room.
    @State private var keepsRoomList = false
    #else
    @State private var columns: NavigationSplitViewVisibility = .all
    #endif
    let startInSetup: Bool
    let onPrepared: () -> Void
    @State private var handledInitialSetup: Bool = false
    @State private var currentLookName: String = ""
    @State private var lookSaveFailure: String? = nil
    @State private var captureIDs: Set<String> = []
    @State private var captureRoomID: UUID?
    @State private var captureTitle = ""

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

    /// iPhone, and iPad windows too narrow for two columns. A split view
    /// collapsed to one column only moves on through a selection it owns, so
    /// tapping a room there highlighted it and went nowhere.
    private var usesCompactNavigation: Bool {
        #if os(iOS)
        return horizontalSizeClass == .compact
        #else
        return false
        #endif
    }

    var body: some View {
        VStack(spacing: 0) {
            if manager.isDemoMode { roomCanvasDemoBanner }
            navigation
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
                session.present(.addLights)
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
            Button("Save") { saveCurrentLook() }
                .disabled(currentLookName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        } message: {
            Text("Save the current settings for \(captureTitle). No light changes.")
        }
        .alert("Look not saved", isPresented: Binding(
            get: { lookSaveFailure != nil },
            set: { if !$0 { lookSaveFailure = nil } }
        )) {
            Button("Retry") { saveCurrentLook() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("\(lookSaveFailure ?? "") \u{201C}\(currentLookName)\u{201D} isn\u{2019}t in your Looks yet.")
        }
        .onChange(of: openRoomRequest) { request in
            consumeOpenRoomRequest(request)
        }
        // Each composer ends its own preview as it closes. One running from
        // the shelf, or lights changed by hand since, are not its business.
        .sheet(isPresented: $session.showingComposer, onDismiss: { session.editingLookID = nil }) {
            if let selectedRoom {
                LookComposerView(
                    room: selectedRoom,
                    target: session.target,
                    editing: session.editingLookID.flatMap { id in manager.scenes.first { $0.id == id } }
                )
                .environmentObject(manager)
            }
        }
        .sheet(isPresented: $session.showingAddOrRepair) {
            AddOrRepairRoomView(
                selectedRoomID: $session.selectedRoomID,
                onFinish: onPrepared,
                openRoom: { session.select(roomID: $0, rooms: manager.rooms, devices: manager.devices) },
                asksBeforeSearching: startInSetup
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
                .managedActionConfirmations(manager)
        }
        .sheet(isPresented: $session.showingLooks) {
            if let selectedRoom {
                LooksLibraryView(
                    room: selectedRoom,
                    target: session.target,
                    review: { session.review($0, manager: manager) },
                    compose: { session.present(.composer) },
                    edit: { look in session.present(.composer, editingLook: look.id) }
                )
                .environmentObject(manager)
            }
        }
        .sheet(isPresented: $session.showingSavedLook) {
            if let plan = session.savedLookPlan {
                SavedLookReview(plan: plan) { choice in
                    session.apply(plan, choice: choice, manager: manager)
                }
                .environmentObject(manager)
            }
        }
        .sheet(isPresented: $session.showingRoomStatus) {
            if let selectedRoom {
                RoomStatusView(room: selectedRoom, openSetup: { session.present(.addLights) }) { changed in
                    session.endSelecting()
                    session.selectedFixtureIDs = changed
                }
                .environmentObject(manager)
            }
        }
    }

    // MARK: Navigation

    @ViewBuilder
    private var navigation: some View {
        if usesCompactNavigation {
            CompactRoomStack(session: session) {
                RoomCanvasSidebar(session: session, isCompact: true)
            } destination: { route in
                switch route {
                case .room: roomDetail
                case .light: lightDetail
                }
            }
        } else {
            NavigationSplitView(columnVisibility: $columns) {
                RoomCanvasSidebar(session: session, isCompact: false, didSelectRoom: {
                    #if os(iOS)
                    if !keepsRoomList { columns = .detailOnly }
                    #endif
                })
                    #if os(macOS)
                    .navigationSplitViewColumnWidth(min: 192, ideal: 218, max: 280)
                    #else
                    .navigationSplitViewColumnWidth(min: 230, ideal: 250, max: 310)
                    #endif
            } detail: {
                NavigationStack {
                    if editorDevice != nil {
                        lightDetail
                    } else {
                        roomDetail
                    }
                }
            }
            .navigationSplitViewStyle(.balanced)
            #if os(iOS)
            .background(GeometryReader { proxy in
                let fits = RoomWorkspaceLayout.keepsRoomList(size: proxy.size)
                Color.clear
                    .onAppear { fitRoomList(fits) }
                    .onChange(of: fits) { fitRoomList($0) }
            }
            // The whole window, so a keyboard can't pass for a rotation.
            .ignoresSafeArea())
            .onChange(of: session.selectedRoomID) { _ in
                if !keepsRoomList { columns = .detailOnly }
            }
            #endif
        }
    }

    #if os(iOS)
    /// Rotating or resizing past the limit opens or closes the list. Within
    /// either side of it, the list stays as the person left it.
    private func fitRoomList(_ fits: Bool) {
        keepsRoomList = fits
        columns = fits ? .all : .detailOnly
    }
    #endif

    @ViewBuilder
    private var roomDetail: some View {
        if let selectedRoom {
            RoomCanvasWorkspace(room: selectedRoom, session: session, demo: manager.isDemoMode)
                .id(selectedRoom.id)
        } else {
            RoomCanvasEmptyState(openSetup: { session.present(.addLights) })
        }
    }

    @ViewBuilder
    private var lightDetail: some View {
        // The page being left stays drawn while Back slides it away.
        let id = session.editorDeviceID ?? session.lastOpenedLightID
        if let device = manager.devices.first(where: { $0.id == id }) {
            LightPageView(
                device: device,
                showsBackButton: !usesCompactNavigation,
                navigate: { session.openLightPage($0) },
                openSetup: { session.present(.addLights) },
                close: { session.closeLightPage() }
            )
            .id(device.id)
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
        guard let selectedRoom else { return }
        let lights = manager.devices(in: selectedRoom)
        let ids = session.target.deviceIDs(in: lights.map(\.id))
        guard !ids.isEmpty else {
            manager.publishError("Choose lights before saving a Look.")
            return
        }
        captureIDs = ids
        captureRoomID = selectedRoom.id
        captureTitle = lights.filter { ids.contains($0.id) }.map(\.label).joined(separator: ", ")
        let formatter = DateFormatter()
        formatter.dateFormat = "EEE h:mm a"
        currentLookName = formatter.string(from: Date())
        session.namingCurrentLook = true
    }

    private func saveCurrentLook() {
        guard let selectedRoom, captureRoomID == selectedRoom.id,
              captureIDs.isSubset(of: manager.devices(in: selectedRoom).map(\.id)) else {
            manager.publishError("The lights in this room changed. Choose the lights to save again.")
            return
        }
        lookSaveFailure = nil
        do {
            _ = try manager.commitCapturedLook(name: currentLookName, deviceIDs: captureIDs)
        } catch {
            // The alert that asked for the name has to finish closing first.
            let reason = error.localizedDescription
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { lookSaveFailure = reason }
        }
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
                .buttonStyle(PolarButtonStyle(kind: .quiet, compact: true))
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
            // The preview's own message is on the shelf already.
            if let summary = manager.lastActionSummary,
               manager.lookPreview == nil || !summary.hasPrefix("Previewing"),
               !(manager.isDemoMode && summary.localizedCaseInsensitiveContains("Sample Room")) {
                HStack(spacing: 10) {
                    Label(summary, systemImage: "info.circle")
                        .fixedSize(horizontal: false, vertical: true)
                    // A preview has its own Keep and Restore on the shelf.
                    if manager.canUndo, manager.lookPreview == nil {
                        Button("Undo") { manager.undo() }
                            .accessibilityHint("Puts the lights back to before this change")
                    }
                    Button {
                        manager.dismissLastActionSummary()
                    } label: {
                        Image(systemName: "xmark").lumenInteractiveTarget(minimumSize: PolarTouch.minimum)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Dismiss")
                    .accessibilityIdentifier("room-dismiss-summary")
                }
                .font(LumenType.body(size: 12, weight: .semibold))
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(Lumen.floor, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Lumen.rule, lineWidth: 1))
            }
            // The persistent Sample Room banner already conveys the entry
            // notice. Keep real errors and their Undo buttons visible.
            if let error = manager.commandError,
               !(manager.isDemoMode && error == DemoWorkspaceController.entryNotice) {
                RoomCanvasCommandToast(
                    message: error,
                    undoAction: manager.commandErrorUndo,
                    dismiss: { manager.commandError = nil }
                )
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, showsPinnedControls ? session.bottomChromeHeight + 8 : 76)
    }

    /// Whether the room's pinned controls are on screen, for a message to sit
    /// above and not on.
    private var showsPinnedControls: Bool {
        guard session.bottomChromeHeight > 0 else { return false }
        if usesCompactNavigation { return session.compactPath == [.room] }
        return session.selectedRoomID != nil && session.editorDeviceID == nil
    }
}

/// The one-column navigation stack. It keeps a path of its own and trades
/// changes with the session, once per change in either direction. Bound to the
/// session directly, the path looked new every time anything in the session
/// published; two of those in one frame and SwiftUI dropped the push ("bound
/// path tried to update multiple times per frame"), so Open did nothing.
private struct CompactRoomStack<Root: View, Destination: View>: View {
    @ObservedObject var session: RoomCanvasSessionStore
    private let root: Root
    private let destination: (RoomCanvasRoute) -> Destination
    @State private var path: [RoomCanvasRoute]

    init(session: RoomCanvasSessionStore, @ViewBuilder root: () -> Root,
         @ViewBuilder destination: @escaping (RoomCanvasRoute) -> Destination) {
        self.session = session
        self.root = root()
        self.destination = destination
        // Arriving from a split view, by rotation or a narrower window, opens
        // on whatever was open there.
        _path = State(initialValue: session.compactPath)
    }

    var body: some View {
        NavigationStack(path: $path) {
            root.navigationDestination(for: RoomCanvasRoute.self, destination: destination)
        }
        .onChange(of: session.compactPath) { wanted in
            if path != wanted { path = wanted }
        }
        // Back, or a swipe from the edge.
        .onChange(of: path) { shown in session.setCompactPath(shown) }
    }
}

private struct RoomCanvasSidebar: View {
    @EnvironmentObject private var manager: LightManager
    @ObservedObject var session: RoomCanvasSessionStore
    /// The whole screen on iPhone, where rows lead somewhere and nobody has a
    /// Command key.
    let isCompact: Bool
    var didSelectRoom: () -> Void = {}

    #if os(iOS)
    private static let showsName = false
    #else
    private static let showsName = true
    #endif
    @State private var renamingRoomID: UUID? = nil
    @State private var renamedRoomName: String = ""

    var body: some View {
        VStack(spacing: 0) {
            // On iOS the navigation bar above this already says LumenDesk.
            if Self.showsName {
                HStack(spacing: 10) {
                    RoomPlanMark(size: 26)
                    Text("LumenDesk")
                        .font(.polarDisplay(18, weight: .bold))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.top, 18)
                .padding(.bottom, 14)
            }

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
                    ForEach(manager.rooms) { room in
                        roomButton(room)
                    }

                    if !manager.scenes.isEmpty {
                        PolarSectionLabel("Saved Looks")
                            .padding(.horizontal, 8)
                            .padding(.top, 18)
                            .padding(.bottom, 4)
                        ForEach(manager.scenes.prefix(8)) { look in
                            Button {
                                session.review(look, manager: manager)
                            } label: {
                                HStack(spacing: 8) {
                                    LookSwatchDots(look: look)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(look.name)
                                            .font(.polarUI(13))
                                            .foregroundStyle(Polar.chalk.opacity(0.86))
                                            .lineLimit(1)
                                        if let scope = sidebarScope(of: look) {
                                            Text(scope)
                                                .font(.polarUI(12))
                                                .foregroundStyle(Polar.meter)
                                                .lineLimit(1)
                                        }
                                    }
                                    Spacer()
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 6)
                                .frame(minHeight: PolarTouch.minimum)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .desktopHelp("Review the lights before applying \(look.name)")
                            .accessibilityLabel("Review \(look.name)\(sidebarScope(of: look).map { " in \($0)" } ?? "")")
                            .accessibilityIdentifier("sidebar-look-\(look.name)")
                            .disabled(session.plan(for: look, manager: manager) == nil)
                            .contextMenu {
                                Button("Review and apply") { session.review(look, manager: manager) }
                                    .disabled(session.plan(for: look, manager: manager) == nil)
                                Button(editTitle(for: look)) {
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
                    session.present(.addLights)
                } label: {
                    Label("Add lights", systemImage: "plus")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(PolarButtonStyle(kind: manager.rooms.isEmpty ? .prominent : .quiet))
                .desktopHelp("Add or repair lights (⌘N)")

                Button {
                    session.present(.settings)
                } label: {
                    Label("Settings", systemImage: "gearshape")
                        .frame(maxWidth: .infinity, minHeight: PolarTouch.minimum, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .font(.polarUI(13))
                .foregroundStyle(Polar.meter)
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

    private func editTitle(for look: LightingScene) -> String {
        if let room = LookDraftBuilder.room(for: look, rooms: manager.rooms, preferring: session.selectedRoomID),
           room.id != session.selectedRoomID {
            return "Open \(room.name) and edit in Composer…"
        }
        return "Edit in Composer…"
    }

    /// The saved scope is separate from what the person has selected.
    private func sidebarScope(of look: LightingScene) -> String? {
        guard let room = LookDraftBuilder.room(for: look, rooms: manager.rooms,
                                               preferring: session.selectedRoomID) else { return nil }
        let count = manager.devices(in: room).filter { look.snapshots[$0.id] != nil }.count
        return "\(room.name) \u{00B7} \(count) light\(count == 1 ? "" : "s")"
    }

    private func roomButton(_ room: Room) -> some View {
        let lights = manager.devices(in: room)
        let missing = manager.missingFixtures(in: room)
        let selected = !isCompact && room.id == session.selectedRoomID
        let summary = RoomStatusSummary(lights: lights, missing: missing, manager: manager)
        let litCount = lights.filter { $0.isOn && !$0.isStale }.count
        let isLive = manager.liveShow(for: .room(room.id)) != nil
        return HStack(spacing: 4) {
            Button {
                session.select(room, devices: lights)
                didSelectRoom()
            } label: {
                HStack(spacing: 10) {
                    RoomLightThumbnail(room: room, lights: lights)
                        .frame(width: isCompact ? 74 : 42, height: isCompact ? 56 : 36)
                        .overlay(alignment: .topTrailing) {
                            if summary.status == .needsAttention || summary.status == .changedElsewhere {
                                Image(systemName: summary.status.symbol)
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(summary.status.color)
                                    .padding(3)
                                    .background(Polar.stage, in: Circle())
                                    .offset(x: 4, y: -3)
                            }
                        }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(room.name)
                            .font(.polarUI(isCompact ? 16 : 13, weight: selected || isCompact ? .semibold : .regular))
                            .foregroundStyle(Polar.chalk)
                            .lineLimit(isCompact ? 2 : 1)
                        Text("\(litCount) of \(summary.total) on")
                            .font(.polarUI(12))
                            .foregroundStyle(Polar.meter)
                            .lineLimit(1)
                            .minimumScaleFactor(0.86)
                        if isLive {
                            Label("Live", systemImage: "waveform")
                                .font(.polarUI(12, weight: .semibold))
                                .foregroundStyle(Polar.select)
                        }
                    }
                    .layoutPriority(1)
                    Spacer(minLength: 0)
                    if isCompact {
                        Image(systemName: "chevron.right")
                            .font(.polarUI(13, weight: .semibold))
                            .foregroundStyle(Polar.meter)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: PolarTouch.minimum, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .frame(maxWidth: .infinity, alignment: .leading)
            .layoutPriority(1)
            .accessibilityElement(children: .ignore)
            .accessibilityAddTraits(.isButton)
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityLabel(room.name)
            .accessibilityValue("\(litCount) of \(summary.total) on. \(summary.title)\(isLive ? ". Live is running" : "")")
            .accessibilityHint("Opens the room")
            .accessibilityIdentifier("room-row-\(room.name)")

            Menu {
                Button("Rename Room") { beginRenaming(room) }
                Button("Delete Room", role: .destructive) { manager.deleteRoom(room.id) }
            } label: {
                Image(systemName: "ellipsis")
                    .frame(width: max(22, PolarTouch.minimum), height: max(30, PolarTouch.minimum))
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Actions for \(room.name)")
            .help("Rename or delete \(room.name)")
            #if os(macOS)
            .menuStyle(.borderlessButton)
            #endif
            .menuIndicator(.hidden)
            .fixedSize()
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(selected ? Polar.raisedHi : isCompact ? Polar.desk : Color.clear)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .stroke(selected || isCompact ? Polar.rule : Color.clear, lineWidth: 1)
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
                RoomPlanMark(size: 56)
                    .opacity(0.85)
            }
            Text("Make the room the interface")
                .font(.polarDisplay(30))
                .foregroundStyle(Polar.chalk)
                .multilineTextAlignment(.center)
            Text("Find a fixture, identify it in the room, then place it where you expect to find it.")
                .font(.polarUI(15))
                .foregroundStyle(Polar.meter)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 460)
            Button(action: openSetup) {
                Label("Add lights", systemImage: "plus")
            }
            .buttonStyle(PolarButtonStyle(kind: .prominent))
            #if os(macOS)
            Text("\u{2318}N")
                .font(.polarMono(11))
                .foregroundStyle(Polar.meter)
            #endif
        }
        .padding(PolarSpacing.lg)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Polar.stage)
    }
}

// MARK: - Live Canvas

@MainActor
private var extendsSelection: Bool {
    #if os(macOS)
    NSEvent.modifierFlags.contains(.command)
    #else
    false
    #endif
}

/// Choose for the space left after the sidebar and navigation bars. An
/// iPad in a narrow window uses the same dock as a phone.
enum RoomWorkspaceLayout {
    static func usesInspector(size: CGSize, accessibilityText: Bool) -> Bool {
        !accessibilityText && size.width >= 760 && size.height >= 560
    }

    static func usesPortraitInspector(size: CGSize, accessibilityText: Bool) -> Bool {
        !accessibilityText && size.width >= 630 && size.height >= 800 && size.height > size.width
    }

    /// An iPad window on its side with space for the 250-point room list and
    /// the inspector layout next to it. Anywhere smaller, the list closes
    /// once a room is chosen.
    static func keepsRoomList(size: CGSize) -> Bool {
        size.width >= 1010 && size.width > size.height
    }

    /// Reserve measured space for the actual dock, heading, and shelf.
    /// Dense rooms can scroll instead of packing targets into unsafe rows.
    static func compactHeight(count: Int, height: CGFloat, reserved: CGFloat) -> CGFloat {
        let minimum: CGFloat = count <= 5 ? 220 : count <= 8 ? 254 : count <= 12 ? 340 : 420
        return min(max(minimum, 390), max(minimum, height - reserved))
    }

    /// Leave 170 points of vertical travel for the two default rows.
    /// Their separation is 26% of that distance, just over a 44-point tap.
    static func verticalInset(height: CGFloat, condensed: Bool) -> CGFloat {
        condensed ? min(42, max(25, (height - 170) / 2)) : 46
    }
}

struct RoomCanvasWorkspace: View {
    @EnvironmentObject private var manager: LightManager
    let room: Room
    @ObservedObject var session: RoomCanvasSessionStore

    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var listOnly = false
    @State private var showingOutput = false
    @State private var headingHeight: CGFloat = 44
    @State private var toolsHeight: CGFloat = 112
    @AppStorage private var guide: RoomGuide
    @AppStorage private var mirrorGuide: Bool

    init(room: Room, session: RoomCanvasSessionStore, demo: Bool = false) {
        self.room = room
        self.session = session
        // Decorative settings are local. They never rewrite saved anchors.
        _guide = AppStorage(wrappedValue: RoomGuide.initial(for: room, demo: demo),
                            RoomGuide.key(for: room.id))
        _mirrorGuide = AppStorage(wrappedValue: false, "LumenDesk.mirrorGuide.\(room.id.uuidString)")
    }

    #if os(iOS)
    private static let isTouch = true
    #else
    private static let isTouch = false
    #endif

    private var currentRoom: Room {
        manager.rooms.first(where: { $0.id == room.id }) ?? room
    }

    private var lights: [LightDevice] { manager.devices(in: currentRoom) }
    private var missing: [MissingFixture] { manager.missingFixtures(in: currentRoom) }
    private var targetIDs: Set<String> { session.target.deviceIDs(in: lights.map(\.id)) }
    private var targets: [LightDevice] {
        let ids = targetIDs
        return lights.filter { ids.contains($0.id) }
    }
    private var targetTitle: String {
        session.target.title(names: Dictionary(lights.map { ($0.id, $0.label) }, uniquingKeysWith: { first, _ in first }),
                             available: lights.map(\.id))
    }

    private var selection: Binding<Set<String>> {
        Binding(
            get: { session.selectedFixtureIDs },
            set: { session.selectedFixtureIDs = $0 }
        )
    }

    var body: some View {
        GeometryReader { geometry in
            if Self.isTouch && hasLights && RoomWorkspaceLayout.usesPortraitInspector(
                size: geometry.size, accessibilityText: typeSize.isAccessibilitySize
            ) {
                portraitLayout(height: geometry.size.height)
                    .onAppear { if session.bottomChromeHeight > 0 { session.bottomChromeHeight = 0 } }
            } else if RoomWorkspaceLayout.usesInspector(size: geometry.size, accessibilityText: typeSize.isAccessibilitySize) {
                wideLayout(width: geometry.size.width)
                    .onAppear { if session.bottomChromeHeight > 0 { session.bottomChromeHeight = 0 } }
            } else {
                compactLayout(height: geometry.size.height)
            }
        }
        .background(Lumen.canvas)
        .navigationTitle(currentRoom.name)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .onChange(of: session.target) { _ in
            if targets.isEmpty { showingOutput = false }
        }
        .onChange(of: running) { _ in showingOutput = false }
        // Changing every previewed light ends the preview. The controls that
        // did it have to stay under the finger.
        .onChange(of: manager.lookPreview?.id) { id in
            if id != nil { showingOutput = false }
        }
        .onDisappear { if session.isArranging { session.isArranging = false } }
    }

    // MARK: Layouts

    private func portraitLayout(height: CGFloat) -> some View {
        VStack(spacing: 0) {
            header
            if running { RoomLiveBar(room: currentRoom, openControls: { session.present(.live) }).padding(.horizontal) }
            ScrollView {
                VStack(spacing: PolarSpacing.sm) {
                    if suspended || isOffline { notices(pinnedLive: true) }
                    planTools
                    if !listOnly || session.isArranging {
                        field(showsGuide: true)
                            .frame(height: min(455, max(290, height * 0.38)))
                    }
                    shelf
                    HStack(alignment: .top, spacing: PolarSpacing.md) {
                        inspector(showsPrimaryControls: true)
                            .background(Polar.desk, in: RoundedRectangle(cornerRadius: Polar.radiusCard))
                        lightList(wide: true)
                    }
                }
                .padding(PolarSpacing.md)
            }
            .scrollDisabled(session.isArranging)
        }
    }

    private func wideLayout(width: CGFloat) -> some View {
        VStack(spacing: 0) {
            header
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    if hasLights {
                        VStack(spacing: 12) {
                            if running || suspended || isOffline {
                                notices(pinnedLive: false)
                            }
                            planTools
                            if listOnly && !session.isArranging {
                                ScrollView { lightList(wide: true) }
                                    .background(Polar.deck, in: RoundedRectangle(cornerRadius: 12))
                            } else {
                                field(showsGuide: true)
                            }
                        }
                        .padding(18)
                        shelf
                            .padding(.horizontal, Self.isTouch ? 18 : 0)
                    } else {
                        emptyRoom
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Polar.stage)
                if hasLights {
                    Divider().overlay(Polar.rule)
                    ScrollView {
                        VStack(spacing: 0) {
                            inspector(showsPrimaryControls: true)
                            Divider().overlay(Polar.rule)
                            if !listOnly || session.isArranging { lightList(wide: true) }
                        }
                    }
                    .frame(width: min(344, max(280, width * 0.272)))
                    .background(Polar.desk)
                }
            }
            .frame(maxHeight: .infinity)
        }
    }

    private var planTools: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                planPicker
                guideMenu
                Spacer(minLength: 4)
                selectionActions
            }
            VStack(spacing: 6) {
                HStack { planPicker; Spacer(); guideMenu }
                PolarFlow { selectionActions }
            }
        }
        .buttonStyle(PolarButtonStyle(kind: .quiet, compact: true))
    }

    private var planPicker: some View {
        Picker("Room view", selection: $listOnly) {
            Text("Plan").tag(false)
            Text("List").tag(true)
        }
        .labelsHidden()
        .pickerStyle(.segmented)
        .frame(width: Self.isTouch ? 126 : 120)
        .frame(minHeight: PolarTouch.minimum)
        .disabled(session.isArranging)
        .accessibilityIdentifier("room-view")
    }

    @ViewBuilder
    private var guideOptions: some View {
        Picker("Visual guide", selection: $guide) {
            ForEach(RoomGuide.allCases, id: \.self) { option in Text(option.rawValue).tag(option) }
        }
        if guide != .outline {
            Toggle("Mirror furnishings", isOn: $mirrorGuide)
        }
    }

    private var guideMenu: some View {
        Menu { guideOptions } label: {
            Label(guide.rawValue, systemImage: "square.split.bottomrightquarter")
                .frame(minHeight: PolarTouch.minimum)
        }
        .fixedSize()
        .disabled(listOnly)
        .accessibilityHint("A visual guide. Changing it leaves the lights in place.")
    }

    private func lightList(wide: Bool = false) -> some View {
        RoomLightList(lights: lights, missing: missing, session: session,
                      style: Self.isTouch && !wide ? .focus : .checklist)
    }

    private var running: Bool { manager.liveShow(for: .room(currentRoom.id)) != nil }
    private var suspended: Bool { manager.suspendedLiveShows.contains { $0.scope == .room(currentRoom.id) } }

    private var inlineOutput: Bool {
        showingOutput && !targets.isEmpty && !session.isArranging && !running
    }

    @ViewBuilder
    private var compactTools: some View {
        if inlineOutput {
            inspector(showsPrimaryControls: false, inlineOnly: true)
                .background(Polar.desk, in: RoundedRectangle(cornerRadius: Polar.radiusCard))
        } else {
            shelf
        }
    }

    @ViewBuilder
    private func compactPage(height: CGFloat) -> some View {
        let count = lights.count + missing.count
        let reserved = max(150, session.bottomChromeHeight) + headingHeight + toolsHeight + 32
        let planHeight = RoomWorkspaceLayout.compactHeight(count: count, height: height, reserved: reserved)
        let listFirst = (listOnly || typeSize.isAccessibilitySize) && !session.isArranging
        VStack(spacing: PolarSpacing.xs) {
            compactHeading
                .background(GeometryReader { proxy in
                    Color.clear.preference(key: HeadingHeightKey.self, value: proxy.size.height)
                })
                .id("room-top")
            if (isOffline || suspended) && !session.isArranging { notices(pinnedLive: true) }
            if listFirst && !inlineOutput { lightList() }
            if !listFirst {
                field(showsGuide: true)
                    .frame(height: planHeight)
            }
            if !session.isArranging {
                if inlineOutput && manager.lookPreview?.owner == .shelf(roomID: room.id) {
                    LookPreviewBar(owner: .shelf(roomID: room.id))
                }
                compactTools
                    .background(GeometryReader { proxy in
                        Color.clear.preference(key: ToolsHeightKey.self, value: proxy.size.height)
                    })
                    .id("room-tools")
                if !listFirst || inlineOutput { lightList() }
                inspector(showsPrimaryControls: running, extrasOnly: !running)
                    .background(Polar.desk, in: RoundedRectangle(cornerRadius: Polar.radiusCard))
            }
        }
        .onPreferenceChange(HeadingHeightKey.self) { value in
            if value > 0 && abs(headingHeight - value) > 1 { headingHeight = value }
        }
        .onPreferenceChange(ToolsHeightKey.self) { value in
            if value > 0 && abs(toolsHeight - value) > 1 { toolsHeight = value }
        }
    }

    private func compactLayout(height: CGFloat) -> some View {
        ScrollViewReader { scroll in
            ScrollView {
                Group {
                    if hasLights {
                        compactPage(height: height)
                    } else {
                        VStack { compactActions; emptyRoom }
                    }
                }
                .padding(.horizontal, PolarSpacing.md)
                .padding(.vertical, 8)
            }
            .scrollDisabled(session.isArranging)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                // Arranging puts the dimmer away, never Stop and restore.
                if hasLights && (running || !session.isArranging) {
                    Group {
                        if running {
                            RoomLiveBar(room: currentRoom, openControls: { session.present(.live) })
                                .padding(12)
                                .background(Polar.desk)
                                .polarPinnedBar()
                        } else {
                            RoomControlDock(
                                target: session.target, targets: targets, title: targetTitle,
                                openLight: { session.openLightPage($0) },
                                targetWholeRoom: { session.targetWholeRoom() },
                                editingOutput: inlineOutput, listOnly: listOnly,
                                shortWindow: height < 410,
                                toggleOutput: {
                                    let opening = !inlineOutput
                                    showingOutput = opening
                                    // Once the controls are laid out, bring them above the
                                    // dock: a phone on its side, a notice or a preview leaves
                                    // them below it. The page doesn't move if they fit.
                                    DispatchQueue.main.async {
                                        if opening {
                                            scroll.scrollTo("room-tools", anchor: .bottom)
                                        } else {
                                            scroll.scrollTo("room-top", anchor: .top)
                                        }
                                    }
                                },
                                toggleList: {
                                    showingOutput = false
                                    listOnly.toggle()
                                    scroll.scrollTo("room-top", anchor: .top)
                                }
                            )
                            .id(targetKey)
                        }
                    }
                    .background(GeometryReader { proxy in
                        Color.clear.preference(key: DockHeightKey.self, value: proxy.size.height)
                    })
                }
            }
            .onPreferenceChange(DockHeightKey.self) { height in
                if abs(session.bottomChromeHeight - height) > 1 { session.bottomChromeHeight = height }
            }
        }
    }

    private struct HeadingHeightKey: PreferenceKey {
        static var defaultValue: CGFloat { 0 }
        static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
    }

    private struct ToolsHeightKey: PreferenceKey {
        static var defaultValue: CGFloat { 0 }
        static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
    }

    private struct DockHeightKey: PreferenceKey {
        static var defaultValue: CGFloat { 0 }
        static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
    }

    private var hasLights: Bool { !lights.isEmpty || !missing.isEmpty }
    private var targetKey: [String] { targets.map(\.id).sorted() }

    // MARK: Header

    private var header: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 18) {
                if !Self.isTouch { roomHeading }
                roomStatus
                Spacer(minLength: 8)
                headerActions
            }
            VStack(alignment: .leading, spacing: 8) {
                if !Self.isTouch { roomHeading }
                HStack { roomStatus; Spacer(); headerActions }
            }
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 12)
        .background(Polar.desk)
        .overlay(alignment: .bottom) { Rectangle().fill(Polar.ruleSoft).frame(height: 1) }
    }

    @ViewBuilder
    private var compactHeading: some View {
        #if os(iOS)
        if session.isArranging {
            selectionBar
        } else if !typeSize.isAccessibilitySize && !session.isSelecting {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) {
                    planPicker
                    statusButton(compact: true)
                    Spacer(minLength: 0)
                    selectButton
                }
                VStack(alignment: .leading, spacing: 0) {
                    HStack { planPicker; Spacer(); selectButton }
                    roomStatus
                }
            }
            .buttonStyle(PolarButtonStyle(kind: .quiet, compact: true))
            .toolbar {
                ToolbarItemGroup(placement: .navigationBarTrailing) {
                    Button { session.present(.live) } label: {
                        Label("Live", systemImage: "waveform")
                    }
                    .accessibilityLabel("Live")
                    Menu {
                        Button { listOnly = false; showingOutput = false; session.isArranging = true } label: {
                            Label("Arrange", systemImage: "arrow.up.and.down.and.arrow.left.and.right")
                        }
                        Menu("Visual guide") { guideOptions }
                        Button { session.present(.looks) } label: {
                            Label("Looks", systemImage: "swatchpalette")
                        }
                        Button { manager.findLights() } label: {
                            Label(manager.isScanning ? "Looking for lights" : "Find lights", systemImage: "arrow.clockwise")
                        }
                        .disabled(manager.isScanning)
                        Button { session.present(.addLights) } label: {
                            Label("Add lights", systemImage: "plus")
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .accessibilityLabel("Room actions")
                }
            }
        } else {
            if !session.isSelecting { compactActions }
            selectionBar
        }
        #else
        compactActions
        selectionBar
        #endif
    }

    private var compactActions: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 6) {
                roomStatus
                Spacer(minLength: 4)
                roomTools
                    .labelStyle(.iconOnly)
            }
            VStack(alignment: .leading, spacing: 4) {
                roomStatus
                PolarFlow { roomTools }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var roomHeading: some View {
        Text(currentRoom.name)
            .font(.polarDisplay(24, weight: .bold))
            .lineLimit(2)
            .accessibilityAddTraits(.isHeader)
    }

    /// One entry for every kind of recovery, including outside changes.
    private var roomStatus: some View { statusButton(compact: false) }

    /// Keep the status in the same 44-point row when a command moves
    /// from Confirmed to Sent, not confirmed. Give the words two lines
    /// before moving the whole button below the picker.
    private func statusButton(compact: Bool) -> some View {
        let summary = RoomStatusSummary(lights: lights, missing: missing, manager: manager)
        let status = summary.status
        let count = summary.counts[status] ?? 0
        return Button { session.present(.roomStatus) } label: {
            HStack(spacing: 6) {
                Image(systemName: status.symbol)
                    .foregroundStyle(status.color)
                VStack(alignment: .leading, spacing: 2) {
                    Text(count == 0 ? status.title : "\(count) \(status.phrase(count: count))")
                        .foregroundStyle(Polar.chalk)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(width: compact ? 94 : nil, alignment: .leading)
                    if let responding = summary.respondingText {
                        Text(responding)
                            .foregroundStyle(Polar.meter)
                            .accessibilityIdentifier("room-responding")
                    }
                }
                Image(systemName: "chevron.right").foregroundStyle(Polar.meter)
            }
            .font(.polarUI(13, weight: .medium))
            .frame(minHeight: PolarTouch.minimum)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(summary.total == 0)
        .accessibilityLabel("Room status")
        .accessibilityValue(summary.title)
        .accessibilityHint("Shows what each light reported and actions for unresolved changes")
        .accessibilityIdentifier("room-status")
    }

    private var headerActions: some View {
        HStack(spacing: 8) { roomTools }
    }

    @ViewBuilder
    private var roomTools: some View {
        Button {
            session.present(.looks)
        } label: {
            Label("Looks", systemImage: "swatchpalette")
        }
        .buttonStyle(PolarButtonStyle(kind: .quiet, compact: true))
        .desktopHelp("Looks (⌘L)")
        Button {
            session.present(.live)
        } label: {
            Label("Live", systemImage: "waveform")
        }
        .buttonStyle(PolarButtonStyle(kind: .quiet, compact: true))
        .desktopHelp("Live (⇧⌘L)")
        Button {
            manager.findLights()
        } label: {
            if manager.isScanning {
                ProgressView().controlSize(.small)
            } else {
                Label("Find", systemImage: "arrow.clockwise")
            }
        }
        .buttonStyle(PolarButtonStyle(kind: .quiet, compact: true))
        .disabled(manager.isScanning)
        .desktopHelp(manager.isScanning ? manager.scanPhase : "Find lights on the local network (⌘R)")
        .accessibilityLabel(manager.isScanning ? "Looking for lights" : "Find lights")
    }

    // MARK: Room content

    private var emptyRoom: some View {
        VStack(spacing: 12) {
            Image(systemName: "lightbulb.slash")
                .font(.system(size: 34, weight: .light))
                .accessibilityHidden(true)
            Text("No lights in \(currentRoom.name)")
                .font(LumenType.display(size: 22, weight: .bold))
                .multilineTextAlignment(.center)
            Text("Add lights to find them on your network and place them here.")
                .foregroundStyle(Lumen.meter)
                .multilineTextAlignment(.center)
            Button("Add lights") { session.present(.addLights) }
                .buttonStyle(PolarButtonStyle(kind: .prominent))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(30)
    }

    @ViewBuilder
    private func notices(pinnedLive: Bool) -> some View {
        if !pinnedLive || !running {
            RoomLiveBar(room: currentRoom, openControls: { session.present(.live) })
        }
        if isOffline { OfflineBanner(room: currentRoom) }
    }

    private func field(showsGuide: Bool) -> some View {
        DirectionARoomField(
            room: currentRoom,
            lights: lights,
            missing: missing,
            selection: selection,
            tapLight: tap,
            openLight: { session.openLightPage($0) },
            allowsArranging: !Self.isTouch || session.isArranging,
            wholeRoom: session.target == .wholeRoom,
            guide: guide,
            showsGuide: showsGuide,
            mirrorGuide: mirrorGuide
        )
    }

    /// The first tap aims the controls at a light; a second tap on it opens
    /// its page.
    private func tap(_ id: String) {
        if Self.isTouch, !session.isSelecting, session.target == .lights([id]) {
            session.openLightPage(id)
        } else {
            session.chooseLight(id, extending: extendsSelection)
        }
    }

    private var shelf: some View {
        LookShelf(
            room: currentRoom,
            target: session.target,
            targetTitle: targetTitle,
            compose: { session.present(.composer) },
            seeAll: { session.present(.looks) },
            review: { session.review($0, manager: manager) },
            targetWholeRoom: { session.targetWholeRoom() }
        )
    }

    private func inspector(showsPrimaryControls: Bool, inlineOnly: Bool = false,
                           extrasOnly: Bool = false) -> some View {
        RoomSelectionInspector(
            room: currentRoom,
            targets: targets,
            title: targetTitle,
            showsPrimaryControls: showsPrimaryControls,
            wholeRoom: session.target == .wholeRoom,
            inlineOnly: inlineOnly, extrasOnly: extrasOnly,
            reset: { session.targetWholeRoom() },
            compose: { session.present(.composer) },
            edit: { session.openLightPage($0) }
        )
        .id(targetKey)
    }

    // MARK: Selection bar

    /// Who the controls act on, and the ways to change that.
    private var selectionBar: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                selectionLabel
                Spacer(minLength: 8)
                selectionActions
            }
            VStack(alignment: .leading, spacing: 8) {
                selectionLabel
                PolarFlow { selectionActions }
            }
        }
        .buttonStyle(PolarButtonStyle(kind: .quiet, compact: true))
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Selection")
    }

    private var selectionLabel: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(targetTitle)
                .font(.polarUI(13, weight: .semibold))
                .foregroundStyle(Polar.chalk)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.updatesFrequently)
            if session.isArranging, Self.isTouch {
                Text("Drag lights to where they are. Scrolling is paused.")
                    .font(.polarUI(12))
                    .foregroundStyle(Polar.meter)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var selectButton: some View {
        Button("Select") { session.beginSelecting() }
            .accessibilityHint("Then tap several lights to control them together")
            .accessibilityIdentifier("begin-select")
    }

    @ViewBuilder
    private var selectionActions: some View {
        if Self.isTouch, session.isArranging {
            Button("Done arranging") { session.isArranging = false }
        } else if Self.isTouch, !session.isSelecting {
            if session.target != .wholeRoom && (running || typeSize.isAccessibilitySize) {
                Button("Whole room") { session.targetWholeRoom() }
                    .accessibilityIdentifier("target-whole-room")
            }
            selectButton
            Button("Arrange") { listOnly = false; session.isArranging = true }
                .accessibilityHint("Then drag lights to where they are in the room")
        } else {
            Button("All") { session.selectAll() }
                .disabled(targets.count == lights.count)
                .help("Select every light in \(currentRoom.name)")
            Button("None") { session.selectNone() }
                // A selection whose lights all left the room is kept on purpose
                // (see RoomWorkspaceSelection.reconciled); None still clears it.
                .disabled(session.selectedFixtureIDs.isEmpty)
                .help("Deselect every light")
            Button("Invert") { session.invertSelection() }
                .help("Select the lights that are not selected, and deselect the rest")
            if Self.isTouch {
                Button("Done") { session.endSelecting() }
                    .accessibilityLabel("Done selecting")
            }
        }
    }

    /// Every light in the room has stopped answering, which on a LAN-only
    /// app means the network is gone rather than one fixture.
    private var isOffline: Bool {
        !manager.isDemoMode && lights.count > 1 && lights.allSatisfy(\.isStale)
    }
}

/// Recompute the indirect light when a fixture changes without rebuilding
/// navigation or the hit targets. The parent keys this by fixture identity.
private struct RoomIllumination<Content: View>: View {
    @StateObject private var observer: RoomOutputState
    let content: () -> Content

    init(_ lights: [LightDevice], @ViewBuilder content: @escaping () -> Content) {
        _observer = StateObject(wrappedValue: RoomOutputState(lights: lights))
        self.content = content
    }

    var body: some View { content() }
}

struct DirectionARoomField: View {
    @EnvironmentObject private var manager: LightManager
    let room: Room
    let lights: [LightDevice]
    /// Saved lights not found yet, drawn in their places.
    var missing: [MissingFixture] = []
    @Binding var selection: Set<String>
    /// One tap on a light. Nil toggles it in the selection.
    var tapLight: ((String) -> Void)? = nil
    /// Opens a light's page (double-click on its orb). Nil where the field
    /// is only a picker, as in Add lights.
    var openLight: ((String) -> Void)? = nil
    /// Whether dragging an orb moves it. Off, a drag that starts on one
    /// scrolls the page like any other.
    var allowsArranging = true
    /// Where a moved light is recorded. Nil saves it to the room; Add lights
    /// stages it instead.
    var moveLight: ((String, PlanAnchor) -> Void)? = nil
    var wholeRoom = false
    var guide: RoomGuide? = nil
    var showsGuide = false
    var mirrorGuide = false
    @AppStorage(AppPreferenceKey.subduedLighting) private var subdued = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var dragOffsets: [String: CGSize] = [:]
    /// The drag-box in progress, in the field's coordinate space.
    @State private var marqueeStart: CGPoint? = nil
    @State private var marqueeEnd: CGPoint? = nil
    /// The selection when the drag-box began, which an extending box adds to.
    @State private var marqueeBase: Set<String> = []
    @State private var marqueeMode: RoomWorkspaceSelection.MarqueeMode = .replace

    #if os(macOS)
    private let usesBlueprint = true
    #else
    private let usesBlueprint = false
    #endif
    private static let coordinateSpaceName = "DirectionARoomField"

    var body: some View {
        GeometryReader { geometry in
            let compactWidth = geometry.size.width < 520
            let condensed = compactWidth || geometry.size.height < 420
            let horizontalInset: CGFloat = compactWidth ? 34 : 54
            let verticalInset = RoomWorkspaceLayout.verticalInset(height: geometry.size.height, condensed: condensed)
            // Names stop fitting well before orbs do; the list below has them.
            let dense = compactWidth && Self.isDense(labels(size: geometry.size, horizontalInset: horizontalInset,
                                                            verticalInset: verticalInset))
            ZStack {
                stageFloor(size: geometry.size, horizontalInset: horizontalInset,
                           verticalInset: verticalInset, compact: compactWidth, condensed: condensed)
                let furnished = guide == .bedroom && (showsGuide || usesBlueprint)
                if let guide, !furnished && (showsGuide || usesBlueprint) {
                    RoomBlueprint(guide: guide, mirrored: mirrorGuide)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                    roomGrid.opacity(guide == .outline ? 0.44 : 0.19)
                        .allowsHitTesting(false)
                }
                RoomIllumination(lights) {
                    if furnished {
                        bedroom(in: geometry.size, horizontal: horizontalInset, vertical: verticalInset)
                    }
                    spatialFieldWash(in: geometry.size, horizontalInset: horizontalInset, verticalInset: verticalInset)
                        .opacity(washOpacity(furnished: furnished))
                        .clipShape(RoundedRectangle(cornerRadius: Polar.radiusStage, style: .continuous))
                }
                .id(lights.map { ObjectIdentifier($0) })
                .allowsHitTesting(false)
                .accessibilityHidden(true)
                if guide == nil {
                    RoundedRectangle(cornerRadius: Polar.radiusStage, style: .continuous)
                        .stroke(Polar.wall, lineWidth: 1)
                        .allowsHitTesting(false)
                }
                roomDetails
                    .allowsHitTesting(false)

                ForEach(missing) { fixture in
                    MissingFixtureNode(fixture: fixture, dense: dense)
                        .frame(width: dense ? 44 : 96, height: Self.nodeHeight(condensed: condensed, dense: dense))
                        .position(point(for: room.anchor(for: fixture.id), size: geometry.size,
                                        horizontalInset: horizontalInset, verticalInset: verticalInset))
                }

                ForEach(lights) { light in
                    let anchor = room.anchor(for: light.id)
                    let offset = dragOffsets[light.id] ?? .zero
                    let center = point(for: anchor, size: geometry.size,
                                       horizontalInset: horizontalInset, verticalInset: verticalInset)
                    FixtureCanvasNode(
                        light: light,
                        segmentProfile: manager.segmentProfile(for: light),
                        activeSegmentState: manager.activeSegmentState(for: light.id),
                        selected: !wholeRoom && selection.contains(light.id),
                        status: RoomCanvasStatus.resolve(light, manager: manager),
                        statusDetail: manager.externalChanges[light.id]?.differenceSummary,
                        compact: compactWidth,
                        condensed: condensed,
                        dense: dense,
                        silhouette: LightPageModel.resolve(light).silhouette,
                        select: { if let tapLight { tapLight(light.id) } else { toggle(light.id) } },
                        open: openLight.map { handler -> () -> Void in { handler(light.id) } }
                    )
                    .frame(width: dense ? 44 : labelWidth(for: light, size: geometry.size, compact: compactWidth),
                           height: Self.nodeHeight(condensed: condensed, dense: dense))
                    .position(x: center.x + offset.width, y: center.y + offset.height)
                    .modifier(ArrangeGesture(
                        isEnabled: allowsArranging,
                        onChanged: { dragOffsets[light.id] = $0 },
                        onEnded: { translation in
                            let x = anchor.x + Double(translation.width / max(1, geometry.size.width - horizontalInset * 2))
                            let y = anchor.y + Double(translation.height / max(1, geometry.size.height - verticalInset * 2))
                            commitMove(light.id, to: PlanAnchor(x: x, y: y))
                            dragOffsets[light.id] = nil
                        }
                    ))
                    // Moving a light never needs the drag.
                    .accessibilityAction(named: "Move left") { move(light, dx: -0.08, dy: 0) }
                    .accessibilityAction(named: "Move right") { move(light, dx: 0.08, dy: 0) }
                    .accessibilityAction(named: "Move up") { move(light, dx: 0, dy: -0.08) }
                    .accessibilityAction(named: "Move down") { move(light, dx: 0, dy: 0.08) }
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
                        marqueeBase = wholeRoom ? [] : selection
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
        for light in lights {
            let center = point(for: room.anchor(for: light.id), size: size,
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

    /// A light's words on a compact stage: its name, and its output below.
    struct NodeLabel {
        var center: CGPoint
        var name: String
        var output: String
        var maxWidth: CGFloat = 72
    }

    private func labels(size: CGSize, horizontalInset: CGFloat, verticalInset: CGFloat) -> [NodeLabel] {
        func center(_ id: String) -> CGPoint {
            point(for: room.anchor(for: id), size: size, horizontalInset: horizontalInset, verticalInset: verticalInset)
        }
        return lights.map {
            NodeLabel(center: center($0.id), name: $0.label, output: $0.isStale ? "No answer" : "100%",
                      maxWidth: nodeWidth(for: $0, compact: true))
        } + missing.map { NodeLabel(center: center($0.id), name: $0.name, output: "Not found", maxWidth: 96) }
    }

    /// Whether some light's words would land on another's words or orb where
    /// they stand, so every light is drawn as a plain 44-point orb. Widths are
    /// estimates from the two fonts, and the heights are the node's own.
    static func isDense(_ labels: [NodeLabel]) -> Bool {
        guard labels.count <= 8 else { return true }
        let orb = CGRect(x: -15, y: -33, width: 30, height: 30)
        func words(_ label: NodeLabel) -> [CGRect] {
            [(label.name, 6.6, 10.0, 17.0), (label.output, 7.2, 28.0, 15.0)].map { text, perCharacter, top, height in
                let width = min(CGFloat(text.count) * perCharacter, label.maxWidth - 8)
                return CGRect(x: -width / 2, y: top, width: width, height: height)
                    .offsetBy(dx: label.center.x, dy: label.center.y)
                    // Touching is fine; sitting on it is not.
                    .insetBy(dx: 2, dy: 1)
            }
        }
        for (index, label) in labels.enumerated() {
            for (other, neighbour) in labels.enumerated() where other != index {
                let inTheWay = words(neighbour) + [orb.offsetBy(dx: neighbour.center.x, dy: neighbour.center.y)]
                if words(label).contains(where: { word in inTheWay.contains { word.intersects($0) } }) { return true }
            }
        }
        return false
    }

    private static func nodeHeight(condensed: Bool, dense: Bool = false) -> CGFloat {
        dense ? 44 : (condensed ? 92 : 118)
    }

    /// Where an anchor falls on the stage, before any drag in progress.
    private func point(for anchor: PlanAnchor, size: CGSize,
                       horizontalInset: CGFloat, verticalInset: CGFloat) -> CGPoint {
        CGPoint(
            x: horizontalInset + (size.width - horizontalInset * 2) * anchor.x,
            y: verticalInset + (size.height - verticalInset * 2) * anchor.y
        )
    }

    private func washOpacity(furnished: Bool) -> Double {
        if subdued || contrast == .increased { return 0.12 }
        if reduceTransparency { return 0.24 }
        return furnished ? 0.35 : 0.82
    }

    private func bedroom(in size: CGSize, horizontal: CGFloat, vertical: CGFloat) -> some View {
        let sources: [BedroomLighting.Source] = lights.compactMap { light in
            guard light.isOn, !light.isStale else { return nil }
            let center = point(for: room.anchor(for: light.id), size: size,
                               horizontalInset: horizontal, verticalInset: vertical)
            let delta = dragOffsets[light.id] ?? .zero
            let position = CGPoint(x: (center.x + delta.width) / max(1, size.width),
                                   y: (center.y + delta.height) / max(1, size.height))
            return BedroomLighting.Source(position: position, color: light.color, brightness: light.brightness)
        }
        return BedroomFloor(tints: BedroomLighting.tints(from: sources, mirrored: mirrorGuide),
                            mirrored: mirrorGuide, subdued: subdued || reduceTransparency || contrast == .increased)
    }

    private func spatialFieldWash(in size: CGSize, horizontalInset: CGFloat, verticalInset: CGFloat) -> some View {
        let radius = max(94, min(size.width, size.height) * (size.width < 520 ? 0.44 : 0.56))
        return ZStack {
            ForEach(lights) { light in
                if light.isOn && !light.isStale {
                    let anchor = room.anchor(for: light.id)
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
                                    primaryColor.opacity(0.75 * max(0.2, light.brightness).squareRoot()),
                                    secondaryColor.opacity(0.28 * max(0.2, light.brightness).squareRoot()),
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
                Spacer()
                if isLiveMusic {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(Lumen.ember)
                            .frame(width: 6, height: 6)
                            .scaleEffect(reduceMotion ? 1.0 : 1.0 + 0.35 * min(1, max(0, snapshot.pulse)))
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

    /// Give neighbouring labels in one plan row a real gap. Never move a
    /// fixture to make the label fit. Its full name stays in the list.
    private func labelWidth(for light: LightDevice, size: CGSize, compact: Bool) -> CGFloat {
        let preferred = nodeWidth(for: light, compact: compact)
        guard !compact else { return preferred }
        let anchor = room.anchor(for: light.id)
        let distances = lights.compactMap { other -> CGFloat? in
            guard other.id != light.id else { return nil }
            let p = room.anchor(for: other.id)
            guard abs(p.y - anchor.y) * (size.height - 92) < 50 else { return nil }
            return CGFloat(abs(p.x - anchor.x)) * (size.width - 108)
        }
        return min(preferred, max(54, (distances.min() ?? preferred + 6) - 6))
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

    private func move(_ light: LightDevice, dx: Double, dy: Double) {
        let anchor = room.anchor(for: light.id)
        commitMove(light.id, to: PlanAnchor(x: anchor.x + dx, y: anchor.y + dy))
    }

    private func commitMove(_ id: String, to anchor: PlanAnchor) {
        if let moveLight { moveLight(id, anchor) } else { manager.setPlanAnchor(anchor, for: id, in: room.id) }
    }
}

/// Drag-to-move, attached only while arranging. A recogniser that is merely
/// ignored would still compete with the scroll view for the touch.
private struct ArrangeGesture: ViewModifier {
    let isEnabled: Bool
    let onChanged: (CGSize) -> Void
    let onEnded: (CGSize) -> Void

    func body(content: Content) -> some View {
        if isEnabled {
            content.highPriorityGesture(
                DragGesture(minimumDistance: 8)
                    .onChanged { onChanged($0.translation) }
                    .onEnded { onEnded($0.translation) }
            )
        } else {
            content
        }
    }
}

/// A saved light that has not been found: its name and place, and no claim
/// about whether it is lit.
private struct MissingFixtureNode: View {
    let fixture: MissingFixture
    let dense: Bool

    var body: some View {
        VStack(spacing: 4) {
            Circle()
                .strokeBorder(Polar.meter.opacity(0.7), style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                .overlay {
                    Image(systemName: fixture.isStillLooking ? "magnifyingglass" : "questionmark")
                        .font(.polarUI(12, weight: .semibold))
                        .foregroundStyle(Polar.meter)
                }
                .frame(width: 32, height: 32)
            if !dense {
                Text(fixture.name)
                    .font(.polarUI(12, weight: .semibold))
                    .foregroundStyle(Polar.meter)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .minimumScaleFactor(0.8)
                Text(fixture.isStillLooking ? "Looking" : "Not found")
                    .font(.polarMono(12))
                    .foregroundStyle(fixture.status.color)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(fixture.name)
        .accessibilityValue(fixture.detail())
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
    /// Orb only: too many lights for names to fit.
    var dense = false
    var silhouette: OrbSilhouette = .bulb
    let select: () -> Void
    var open: (() -> Void)? = nil

    private var orbSize: CGFloat { dense ? 26 : (compact ? 30 : (condensed ? 34 : 42)) }

    var body: some View {
        VStack(spacing: 4) {
            ZStack(alignment: .topTrailing) {
                GlowingOrb(color: primaryGlowColor, level: light.brightness, isOn: light.isOn,
                           silhouette: silhouette, size: orbSize, selected: selected,
                           stale: light.isStale, showsLevel: true)
                    .overlay(alignment: .topLeading) {
                        if selected {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.polarUI(14, weight: .semibold))
                                .symbolRenderingMode(.palette)
                                .foregroundStyle(Polar.stage, Color.white)
                                .background(Color.white, in: Circle())
                                .accessibilityHidden(true)
                        }
                    }
                if status != .confirmed {
                    Image(systemName: status.symbol)
                        .font(.system(size: condensed ? 9 : 11, weight: .bold))
                        .foregroundStyle(status.color)
                        .padding(3)
                        .background(Polar.desk, in: Circle())
                        .offset(x: 4, y: -4)
                }
            }
            .frame(height: orbSize + (dense ? 10 : 18))
            if !dense {
                segmentBadge
                VStack(spacing: 0) {
                    Text(light.label)
                        .font(.polarUI(compact ? 12 : 13, weight: .semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.80)
                    if !compact || light.isStale || !light.isOn {
                        Text(outputText)
                            .font(.polarMono(12))
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                    }
                }
                .foregroundStyle(selected ? Polar.stage : Polar.chalk)
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(selected ? Polar.chalk : Polar.stage.opacity(0.93),
                            in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
        }
        // The stage is a fixed drawing; the list and controls carry the same
        // words at any text size.
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 4)
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        #if os(macOS)
        .onTapGesture(count: 2) { open?() }
        #endif
        .onTapGesture(count: 1, perform: select)
        .desktopHelp(helpText)
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(light.label)
        .accessibilityValue("\(selected ? "Selected, " : "")\(statusText), \(light.isOn ? "on" : "off"), \(Int(light.brightness * 100)) percent")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityAction(.default, select)
        .accessibilityAction(named: "Open light page") { open?() }
        .accessibilityIdentifier("orb-\(light.label)")
    }

    private var outputText: String {
        light.isStale ? "No answer" : (light.isOn ? "\(Int((light.brightness * 100).rounded()))%" : "Off")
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

/// The room's lights by name, so a light can be picked without finding its
/// orb. It sits outside `RoomSelectionInspector`, which is rebuilt whenever
/// the selection changes; inside it, every tick would throw the list's scroll
/// position away.
private struct RoomLightList: View {
    enum Style {
        /// Wide layouts give membership its own control beside the name.
        case checklist
        /// Touch: a tap aims the controls at one light, and Select mode turns
        /// the same rows into a checklist.
        case focus
    }

    let lights: [LightDevice]
    let missing: [MissingFixture]
    @ObservedObject var session: RoomCanvasSessionStore
    let style: Style
    private var rowHeight: CGFloat { max(32, PolarTouch.minimum) }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            PolarSectionLabel("Lights in room")
                .padding(.horizontal, 18)
            rows
        }
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Lumen.floor.opacity(0.66))
        .overlay(alignment: .bottom) { Rectangle().fill(Lumen.rule).frame(height: 1) }
    }

    private var rows: some View {
        VStack(spacing: 0) {
            ForEach(lights) { light in
                RoomLightRow(
                    light: light,
                    isSelected: session.selectedFixtureIDs.contains(light.id),
                    // The untouched whole-room default isn't a row of ticks.
                    showsCheckbox: style == .checklist || session.isSelecting,
                    separateCheckbox: style == .checklist && !session.isSelecting,
                    marksFocus: session.target != .wholeRoom,
                    tap: { session.chooseLight(light.id, extending: extendsSelection) },
                    toggle: { session.chooseLight(light.id, extending: true) },
                    open: { session.openLightPage(light.id) }
                )
                .frame(minHeight: rowHeight)
            }
            ForEach(missing) { fixture in
                HStack(spacing: 10) {
                    Image(systemName: fixture.isStillLooking ? "magnifyingglass" : "questionmark.circle")
                        .foregroundStyle(fixture.status.color)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(fixture.name).font(.polarUI(13)).foregroundStyle(Polar.chalk)
                        Text(fixture.detail()).font(.polarUI(12)).foregroundStyle(Polar.meter)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 4)
                .frame(minHeight: rowHeight)
                .accessibilityElement(children: .combine)
            }
        }
        .padding(.horizontal, 12)
    }
}

private struct RoomLightRow: View {
    @EnvironmentObject private var manager: LightManager
    @Environment(\.dynamicTypeSize) private var typeSize
    @ObservedObject var light: LightDevice
    let isSelected: Bool
    let showsCheckbox: Bool
    let separateCheckbox: Bool
    let marksFocus: Bool
    let tap: () -> Void
    let toggle: () -> Void
    let open: () -> Void

    private var output: String {
        light.isStale ? "Not answering" : (light.isOn ? "\(Int((light.brightness * 100).rounded()))%" : "Off")
    }

    var body: some View {
        HStack(spacing: separateCheckbox && PolarTouch.minimum > 0 ? 2 : 10) {
            if separateCheckbox {
                Button(action: toggle) {
                    PolarCheckmark(isOn: isSelected && marksFocus)
                        .frame(width: max(26, PolarTouch.minimum), height: max(28, PolarTouch.minimum))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Include \(light.label)")
                .accessibilityIdentifier("include-light-\(light.label)")
                .accessibilityValue(isSelected && marksFocus ? "Selected" : "Not selected")
            }
            Button(action: tap) {
                HStack(spacing: 8) {
                    if showsCheckbox && !separateCheckbox { PolarCheckmark(isOn: isSelected) }
                    Circle()
                        .fill(light.isOn && !light.isStale ? light.color : Polar.raised)
                        .overlay(Circle().stroke(Polar.rule, lineWidth: 1))
                        .frame(width: 10, height: 10)
                    Text(light.label)
                        .font(LumenType.body(size: 13, weight: isSelected && marksFocus ? .semibold : .regular))
                        .foregroundStyle(Polar.chalk)
                        .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
                        .fixedSize(horizontal: false, vertical: true)
                        .multilineTextAlignment(.leading)
                        .truncationMode(.middle)
                    Spacer(minLength: 6)
                    let status = RoomCanvasStatus.resolve(light, manager: manager)
                    if status != .confirmed {
                        Image(systemName: status.symbol)
                            .foregroundStyle(status.color)
                            .accessibilityLabel(status.title)
                    }
                    Text(output)
                        .font(.polarMono(12))
                        .foregroundStyle(Polar.meter)
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 4)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .ignore)
            .accessibilityAddTraits(.isButton)
            .accessibilityAddTraits(isSelected && marksFocus ? .isSelected : [])
            .accessibilityLabel("\(light.label), \(RoomCanvasStatus.resolve(light, manager: manager).title)")
            .accessibilityValue(output)
            #if os(iOS)
            .accessibilityHint(showsCheckbox && !separateCheckbox ? "Adds or removes this light" : "Aims the controls at just this light")
            #else
            .desktopHelp("Click to focus. Command-click to add or remove.")
            #endif
            .accessibilityAction(.default, tap)
            .accessibilityAction(named: "Open light page", open)
            .accessibilityIdentifier("light-row-\(light.label)")
            #if os(iOS)
            if !showsCheckbox || separateCheckbox {
                Button(action: open) {
                    Image(systemName: "chevron.right")
                        .font(.polarUI(13, weight: .semibold))
                        .foregroundStyle(Polar.meter)
                        .lumenInteractiveTarget()
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Open \(light.label)\u{2019}s page")
            }
            #endif
        }
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(isSelected && marksFocus ? Polar.raised : Color.clear)
        )
    }
}

private struct RoomSelectionInspector: View {
    @EnvironmentObject private var manager: LightManager
    let room: Room
    let targets: [LightDevice]
    /// Who this acts on, in the same words as everywhere else in the room.
    let title: String
    /// Power and brightness, unless they are pinned below the page.
    let showsPrimaryControls: Bool
    let wholeRoom: Bool
    let reset: () -> Void
    let inlineOnly: Bool
    let extrasOnly: Bool
    @State private var editingColor = true
    @State private var pendingOutput: OutputChange?
    @State private var confirmingReplacement = false

    private enum OutputChange {
        case white(Int)
        case colour(Color)
    }
    let compose: () -> Void
    let edit: (String) -> Void
    @StateObject private var output: RoomOutputState
    @State private var renamingFixtureID: String? = nil
    @State private var renamedFixtureName: String = ""

    init(room: Room, targets: [LightDevice], title: String, showsPrimaryControls: Bool,
         wholeRoom: Bool, inlineOnly: Bool, extrasOnly: Bool, reset: @escaping () -> Void,
         compose: @escaping () -> Void, edit: @escaping (String) -> Void) {
        self.room = room
        self.targets = targets
        self.title = title
        self.showsPrimaryControls = showsPrimaryControls
        self.wholeRoom = wholeRoom
        self.inlineOnly = inlineOnly
        self.extrasOnly = extrasOnly
        self.reset = reset
        self.compose = compose
        self.edit = edit
        _output = StateObject(wrappedValue: RoomOutputState(lights: targets))
    }

    private var ids: Set<String> { Set(targets.map(\.id)) }
    private var averageKelvin: Double { RoomOutputState.kelvin(of: targets) }
    private var temperature: LightTemperature.Shared {
        LightTemperature.shared(by: targets.map { ($0.label, $0.temperatureRange) })
    }

    private var heading: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                PolarSectionLabel("Controlling")
                Spacer(minLength: 4)
                if !wholeRoom {
                    Button("Whole room", action: reset)
                        .font(.polarUI(13, weight: .medium))
                        .foregroundStyle(Polar.select)
                        .buttonStyle(.plain)
                        .frame(minHeight: PolarTouch.minimum)
                        .contentShape(Rectangle())
                        .accessibilityIdentifier("inspector-whole-room")
                }
            }
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(wholeRoom && !targets.isEmpty ? "Whole room" : title)
                        .font(.polarDisplay(22, weight: .bold))
                        .fixedSize(horizontal: false, vertical: true)
                    if wholeRoom && !targets.isEmpty {
                        Text("\(targets.filter { $0.isOn && !$0.isStale }.count) of \(targets.count) on")
                            .font(.polarUI(13)).foregroundStyle(Polar.meter)
                    } else if targets.count == 1, let light = targets.first {
                        let model = LightPageModel.resolve(light).modelLine
                        Text(model.isEmpty ? light.brand.displayName : model)
                            .font(.polarUI(13)).foregroundStyle(Polar.meter)
                    } else if !wholeRoom && !targets.isEmpty {
                        Text(targets.map(\.label).joined(separator: " + "))
                            .font(.polarUI(13)).foregroundStyle(Polar.meter)
                            .lineLimit(2)
                    }
                }
                Spacer(minLength: 0)
                if showsPrimaryControls && !targets.isEmpty {
                    RoomPowerButtons(output: output, targets: targets, targetName: title)
                }
            }
        }
    }

    @ViewBuilder
    private var additionalTools: some View {
        if targets.count == 1, let device = targets.first {
            Button { edit(device.id) } label: {
                Label(hasSpatialEditor(device) ? "Light details · \(capabilityObject(device))" : "Light details",
                      systemImage: "slider.horizontal.3")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(PolarButtonStyle(kind: .quiet))
            .desktopHelp("Open this light\u{2019}s own page (⌘↩)")
            DisclosureGroup("Options and capabilities") {
                VStack(alignment: .leading, spacing: 10) {
                    uplighterZoneControls
                    capabilityDetail
                }
                .padding(.top, 8)
            }
            .font(.polarUI(13))
            .foregroundStyle(Polar.meter)
        }
        if !wholeRoom { ExternalChangeNotice(deviceIDs: ids) }
        if !showsPrimaryControls {
            Button(action: compose) {
                Label("Compose a Look", systemImage: "paintpalette.fill")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(PolarButtonStyle(kind: .quiet))
            .accessibilityHint("Starts with \(title)")
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: inlineOnly ? 6 : 14) {
            if showsPrimaryControls { heading }
            if targets.isEmpty {
                Text("Pick one or more lights to control them.")
                    .font(.polarUI(13)).foregroundStyle(Polar.meter)
            } else {
                if showsPrimaryControls {
                    RoomBrightnessSlider(output: output, targets: targets, targetName: title)
                }
                if !extrasOnly {
                    Picker("Output", selection: $editingColor) {
                        Text("Color").tag(true)
                        Text("White").tag(false)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(minHeight: PolarTouch.minimum)
                    .accessibilityIdentifier("room-output-mode")
                    if editingColor { colorControls } else { whitePoint }
                }
                if !inlineOnly { additionalTools }
            }
        }
        .padding(inlineOnly ? 6 : 16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .confirmationDialog("Replace the layout on \(title)?", isPresented: $confirmingReplacement,
                            titleVisibility: .visible, presenting: pendingOutput) { change in
            Button("Use one color", role: .destructive) { send(change) }
            Button("Keep layout", role: .cancel) {}
        } message: { _ in
            Text("This changes the selected lights to a solid color. Open Light details to edit individual zones instead.")
        }
        .alert("Rename light", isPresented: Binding(
            get: { renamingFixtureID != nil },
            set: { if !$0 { renamingFixtureID = nil } }
        )) {
            TextField("Light name", text: $renamedFixtureName)
            Button("Cancel", role: .cancel) { renamingFixtureID = nil }
            Button("Save") {
                if let renamingFixtureID {
                    manager.setCustomName(renamingFixtureID, name: renamedFixtureName)
                }
                renamingFixtureID = nil
            }
        } message: {
            Text("Leave it empty to use the name the light reports.")
        }
    }

    /// Brightness and power are independent. A solid output, however,
    /// can replace an active strip, matrix or panel design.
    private func request(_ change: OutputChange) {
        let replacesLayout = targets.contains { light in
            let state = manager.snapshot(light)
            return state.segments != nil || state.matrix != nil || state.nanoleafDesign != nil
        }
        guard replacesLayout else { send(change); return }
        pendingOutput = change
        confirmingReplacement = true
    }

    private func send(_ change: OutputChange) {
        switch change {
        case .white(let kelvin):
            manager.setKelvin(deviceIDs: ids, kelvin: kelvin)
        case .colour(let color):
            manager.setColor(deviceIDs: ids, color: color)
        }
    }

    private var colorReadout: String {
        guard let first = targets.first else { return "" }
        if targets.dropFirst().contains(where: { $0.color.rgbDistance(to: first.color) > 0.012 }) { return "Mixed" }
        return LightManager.hexString(first.color)
    }

    private var picker: some View {
        ColorPicker("Custom color", selection: Binding(
            get: { targets.first?.color ?? .white },
            set: { request(.colour($0)) }
        ), supportsOpacity: false)
        .polarColorWell(targets.first?.color ?? .white, width: 44, height: max(24, PolarTouch.minimum))
        .accessibilityLabel("Custom color for \(title)")
        .accessibilityValue(colorReadout)
    }

    private var colorControls: some View {
        VStack(alignment: .leading, spacing: 6) {
            PolarFlow(spacing: inlineOnly ? 1 : (PolarTouch.minimum > 0 ? 2 : 4)) {
                ForEach(Self.accents, id: \.name) { swatch in
                    let chosen = targets.allSatisfy { $0.color.rgbDistance(to: swatch.color) < 0.012 }
                    Button { request(.colour(swatch.color)) } label: {
                        Circle().fill(swatch.color).frame(width: 28, height: 28)
                            .overlay {
                                if chosen {
                                    Image(systemName: "checkmark")
                                        .font(.polarUI(13, weight: .bold))
                                        .foregroundStyle(Polar.stage)
                                }
                            }
                            .frame(minWidth: PolarTouch.minimum, minHeight: PolarTouch.minimum)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(chosen ? .isSelected : [])
                    .accessibilityLabel("Set \(title) to \(swatch.name)")
                }
                if inlineOnly { picker }
            }
            if !inlineOnly {
                HStack {
                    picker
                    Text("Custom color").font(.polarUI(13, weight: .medium))
                    Spacer(minLength: 0)
                    Text(colorReadout).font(.polarMono(12)).foregroundStyle(Polar.meter)
                }
            }
        }
    }

    /// Each at full value. A LIFX light reports its color that way, with the
    /// level apart, so a darker swatch would lose its tick once it answers.
    private static let accents: [(name: String, color: Color)] = [
        ("honey", Color(hex: 0xFFAD65)), ("coral", Color(hex: 0xFF7969)),
        ("rose", Color(hex: 0xFF72AA)), ("iris", Color(hex: 0xAE96FF)),
        ("sky", Color(hex: 0x62DAFF)), ("mint", Color(hex: 0x7FFFCA))
    ]

    /// Only offer points in the intersection of the actual device ranges.
    private var whitePoint: some View {
        let shared = temperature
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                Text("White point").font(.polarUI(14, weight: .medium))
                Spacer(minLength: 4)
                if let range = shared.range {
                    #if os(macOS)
                    if RoomOutputState.hasMixedKelvin(targets) {
                        Text("Mixed").font(.polarUI(12)).foregroundStyle(Polar.meter)
                    }
                    RoomValueField(label: "White point of \(title) in kelvin",
                                   value: Int(averageKelvin), range: range, unit: "K") {
                        request(.white($0))
                    }
                    #else
                    Text(kelvinValueLabel).font(.polarMono(12))
                    #endif
                }
            }
            if let range = shared.range {
                LumenFader(
                    label: "White point of \(title)",
                    value: Binding(
                        get: { min(Double(range.upperBound), max(Double(range.lowerBound), averageKelvin)) },
                        set: { request(.white(Int($0))) }
                    ),
                    range: Double(range.lowerBound)...Double(range.upperBound),
                    step: 100,
                    track: .kelvin,
                    format: { _ in kelvinValueLabel },
                    showsHeader: false
                )
                HStack {
                    Text(LightTemperature.label(range.lowerBound))
                    Spacer()
                    Text(LightTemperature.label(range.upperBound))
                }
                .font(.polarUI(12))
                .foregroundStyle(Polar.meter)
            }
            if let note = shared.note {
                Text(note)
                    .font(.polarUI(12))
                    .foregroundStyle(Polar.meter)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var kelvinValueLabel: String {
        let value = LightTemperature.label(Int(averageKelvin))
        return RoomOutputState.hasMixedKelvin(targets) ? "Mixed \u{00B7} \(value) average" : value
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
                    Text("Lamp zones · changes immediately")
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
                                .buttonStyle(PolarButtonStyle(kind: isCurrent ? .selected : .quiet, compact: true))
                                .accessibilityAddTraits(isCurrent ? .isSelected : [])
                            }
                            ForEach(0..<min(profile.zoneNames.count, state.segmentCount), id: \.self) { zone in
                                let isCurrent = state.poweredSegments == [zone]
                                Button("\(profile.zoneShortName(zone)) only") {
                                    var next = state
                                    next.setPoweredSegments([zone])
                                    manager.applySegments(device, state: next)
                                }
                                .buttonStyle(PolarButtonStyle(kind: isCurrent ? .selected : .quiet, compact: true))
                                .accessibilityAddTraits(isCurrent ? .isSelected : [])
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
                            .buttonStyle(PolarButtonStyle(kind: .quiet, compact: true))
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
                            .accessibilityLabel("\(profile.zoneName(index)) color")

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
                Text("What this light can do")
                    .font(LumenType.instrumentLabel(size: 10))
                    .tracking(1)
                    .foregroundStyle(Lumen.meter)
                Text(capabilityName(device))
                    .font(LumenType.body(size: 13, weight: .semibold))
                Text(capabilitySummary(device))
                    .font(LumenType.body(size: 12))
                    .foregroundStyle(Lumen.meter)
                HStack(spacing: 8) {
                    Button("Rename light") {
                        renamedFixtureName = device.label
                        renamingFixtureID = device.id
                    }
                    .buttonStyle(PolarButtonStyle(kind: .quiet, compact: true))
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
        case .solid: return "Single color · \(device.brand.displayName)"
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
            if let limit { return "Carries spatial color with up to \(limit) active zones." }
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
    let target: RoomTarget
    let targetTitle: String
    let compose: () -> Void
    let seeAll: () -> Void
    let review: (LightingScene) -> Void
    let targetWholeRoom: () -> Void
    @State private var renamingLookID: UUID? = nil
    @State private var renamedLookName: String = ""
    @State private var showingHistoryFor: LightingScene? = nil
    @Environment(\.dynamicTypeSize) private var typeSize

    /// Everything on the shelf goes to these lights and no others.
    private var ids: Set<String> { target.deviceIDs(in: manager.devices(in: room).map(\.id)) }
    private var roomLooks: [LightingScene] {
        let members = Set(room.lightIDs)
        return manager.scenes.filter { !Set($0.snapshots.keys).isDisjoint(with: members) }
    }

    private var tileHeight: CGFloat {
        if typeSize.isAccessibilitySize { return 132 }
        return PolarTouch.minimum > 0 ? 56 : 82
    }

    private var previewing: Bool { manager.lookPreview?.owner == .shelf(roomID: room.id) }

    private func shelfHeading(_ ids: Set<String>) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Looks")
                .font(LumenType.display(size: 18, weight: .bold))
                .accessibilityAddTraits(.isHeader)
            Text(ids.isEmpty ? "No lights selected" : targetTitle)
                .font(.polarUI(12))
                .foregroundStyle(Polar.meter)
                .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
                .accessibilityLabel(ids.isEmpty ? "No lights selected" : "Applies to \(targetTitle)")
                .accessibilityIdentifier("shelf-target")
            if ids.isEmpty {
                Button("Use the whole room", action: targetWholeRoom)
                    .buttonStyle(PolarButtonStyle(kind: .quiet, compact: true))
            }
        }
    }

    private var shelfButtons: some View {
        HStack(spacing: 6) {
            Button(action: seeAll) {
                Image(systemName: "square.grid.2x2")
                    .frame(width: max(26, PolarTouch.minimum), height: max(26, PolarTouch.minimum))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(Polar.select)
            .accessibilityLabel("See all Looks")
            .desktopHelp("Open the Looks library")
            Menu {
                LightingThemeCategoryMenuContent { theme in
                    _ = manager.startLookPreview(
                        theme, deviceIDs: ids, in: .room(room.id), transitionDuration: 1.2,
                        owner: .shelf(roomID: room.id)
                    )
                }
            } label: {
                Text("Preview Looks")
                    .font(.polarUI(13, weight: .semibold))
                    .foregroundStyle(Polar.select)
                    .frame(minHeight: max(30, PolarTouch.minimum))
                    .contentShape(Rectangle())
            }
            #if os(macOS)
            .menuStyle(.borderlessButton)
            #endif
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel("Preview Looks")
            .accessibilityIdentifier("room-preview-looks")
            .desktopHelp("Preview a theme without saving a Look")
            .accessibilityHint("Previews on \(targetTitle). You can keep it or restore the lights.")
            .disabled(ids.isEmpty)
            Button(action: compose) {
                Image(systemName: "plus")
                    .font(.polarUI(15, weight: .semibold))
                    .frame(width: max(30, PolarTouch.minimum), height: max(30, PolarTouch.minimum))
                    .background(Polar.raised, in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Compose a Look")
            .accessibilityIdentifier("compose")
            .desktopHelp("New Look (⇧⌘N)")
        }
    }

    private func quickLook(_ template: RoomLookTemplate, width: CGFloat) -> some View {
        let theme = LightingCatalog.theme(withID: template.themeID)
        return Button {
            guard let theme else { return }
            manager.applyTheme(theme, deviceIDs: ids, in: .room(room.id))
        } label: {
            Text(template.name)
                .font(.polarUI(13, weight: .semibold))
                .lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
                .minimumScaleFactor(0.82)
                .foregroundStyle(Color.white)
                .shadow(color: Color.black.opacity(0.8), radius: 2, y: 1)
                .padding(7)
                .frame(width: width, height: tileHeight, alignment: .bottomLeading)
                .background(LookArtwork(colors: theme?.colors.prefix(4).map(\.color) ?? [], symbol: template.symbol))
                .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.14), lineWidth: 1))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(ids.isEmpty || theme == nil)
        .accessibilityLabel("Apply \(template.name) to \(targetTitle)")
        .accessibilityIdentifier("quick-look-\(template.id)")
    }

    var body: some View {
        let ids = ids
        VStack(alignment: .leading, spacing: 4) {
            if previewing {
                LookPreviewBar(owner: .shelf(roomID: room.id))
            } else {
                if typeSize.isAccessibilitySize {
                    shelfHeading(ids)
                    shelfButtons
                } else {
                    HStack(alignment: .center, spacing: 6) {
                        shelfHeading(ids)
                        Spacer(minLength: 0)
                        shelfButtons
                    }
                }
                GeometryReader { proxy in
                    let width = max(typeSize.isAccessibilitySize ? 168 : 60, (proxy.size.width - 24) / 4)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(RoomLookTemplate.everyday) { template in
                                quickLook(template, width: width)
                            }
                            ForEach(roomLooks) { look in
                                let reached = ids.intersection(look.snapshots.keys).count
                                HStack(spacing: 0) {
                                    Button {
                                        review(look)
                                    } label: {
                                        HStack(spacing: 8) {
                                            LookMiniPalette(look: look)
                                            Text(look.name).lineLimit(1)
                                        }
                                    }
                                    .buttonStyle(RoomLookButtonStyle())
                                    .disabled(ids.isEmpty || !manager.devices(in: room).contains { look.snapshots[$0.id] != nil })
                                    .accessibilityLabel("Apply \(look.name)")
                                    .accessibilityValue(reached == 0
                                                        ? "Outside the selection. Review its saved lights."
                                                        : "Changes \(reached) light\(reached == 1 ? "" : "s")")
                                    .contextMenu { lookActions(look) }
                                    #if os(iOS)
                                    // A long press is easy to miss; this isn't.
                                    Menu { lookActions(look) } label: {
                                        Image(systemName: "ellipsis").lumenInteractiveTarget()
                                    }
                                    .accessibilityLabel("Actions for \(look.name)")
                                    #endif
                                }
                            }

                            Button {
                                NotificationCenter.default.post(name: .lumenSaveCurrentLook, object: nil)
                            } label: {
                                Label("Save current", systemImage: "plus")
                            }
                            .buttonStyle(RoomLookButtonStyle(emphasized: true))
                            .accessibilityLabel("Save the current settings for \(targetTitle)")
                            .disabled(ids.isEmpty)
                        }
                    }
                }
                .frame(height: tileHeight)
            }
        }
        .padding(.horizontal, PolarTouch.minimum > 0 ? 0 : 18)
        .padding(.vertical, PolarTouch.minimum > 0 ? 4 : 12)
        .background(Polar.stage)
        .overlay(alignment: .top) { Rectangle().fill(Lumen.rule).frame(height: 1) }
        .sheet(item: $showingHistoryFor) { look in
            LookHistoryView(lookID: look.id).environmentObject(manager)
        }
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

    @ViewBuilder
    private func lookActions(_ look: LightingScene) -> some View {
        Button("Rename Look") {
            renamedLookName = look.name
            renamingLookID = look.id
        }
        Button("Duplicate Look") { manager.duplicateLook(look.id) }
        if !manager.revisions(for: look.id).isEmpty {
            Button("Previous versions\u{2026}") { showingHistoryFor = look }
        }
        Button("Delete Look", role: .destructive) { manager.deleteScene(look.id) }
    }
}

private struct RoomLookButtonStyle: ButtonStyle {
    var emphasized = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(LumenType.body(size: 12, weight: .semibold))
            .foregroundStyle(emphasized ? Lumen.canvas : Lumen.graphite)
            .padding(.horizontal, 13)
            .frame(minHeight: max(38, PolarTouch.minimum))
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
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if let undoAction {
                Button("Undo", action: undoAction)
                    .buttonStyle(PolarButtonStyle(kind: .quiet, compact: true))
            }
            Button(action: dismiss) {
                Image(systemName: "xmark").lumenInteractiveTarget(minimumSize: PolarTouch.minimum)
            }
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
