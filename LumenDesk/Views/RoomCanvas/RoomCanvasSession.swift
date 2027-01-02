import Foundation
import SwiftUI

// MARK: - What the room's controls act on

/// The lights a room control, theme, preview or new Look is aimed at.
///
/// "Nobody has chosen yet" and "the person chose none" used to be the same
/// empty set, so pressing None turned the next action into All. They are two
/// cases here, and nothing converts one into the other.
enum RoomTarget: Equatable {
    /// The default on opening a room: every light in it, including ones that
    /// answer later.
    case wholeRoom
    /// Exactly these lights. An empty set is an explicit none.
    case lights(Set<String>)

    func deviceIDs(in available: [String]) -> Set<String> {
        switch self {
        case .wholeRoom: return Set(available)
        case .lights(let ids): return ids.intersection(available)
        }
    }

    /// Names who a control is about to change: "Whole room · 4 lights",
    /// "Bedside", "2 of 4 lights", "No lights selected".
    func title(names: [String: String], available: [String]) -> String {
        let ids = deviceIDs(in: available)
        switch self {
        case .wholeRoom:
            guard !available.isEmpty else { return "No lights" }
            return "Whole room \u{00B7} \(available.count) light\(available.count == 1 ? "" : "s")"
        case .lights:
            if ids.isEmpty { return "No lights selected" }
            if ids.count == 1, let id = ids.first { return names[id] ?? "1 light" }
            return "\(ids.count) of \(available.count) lights"
        }
    }
}

/// Freeze the room and recipients before showing a saved Look. A late
/// discovery or a move between rooms must never expand a reviewed action.
struct SavedLookPlan: Equatable {
    let look: LightingScene
    let roomID: UUID
    let roomName: String
    let changesRoom: Bool
    let saved: [String]
    let overlap: [String]
    let omittedCount: Int

    init?(look: LightingScene, rooms: [Room], currentID: UUID?, target: RoomTarget, available: Set<String>) {
        guard let room = LookDraftBuilder.room(for: look, rooms: rooms, preferring: currentID) else { return nil }
        let origin = rooms.first { $0.id == currentID }
        let selected = target.deviceIDs(in: (origin?.lightIDs ?? []).filter(available.contains))
        // None, including a selection whose lights disappeared, stays none.
        if case .lights = target, selected.isEmpty { return nil }
        let found = room.lightIDs.filter { available.contains($0) && look.snapshots[$0] != nil }
        guard !found.isEmpty else { return nil }
        self.look = look
        roomID = room.id
        roomName = room.name
        changesRoom = room.id != currentID
        saved = found
        overlap = room.id == currentID ? found.filter(selected.contains) : []
        omittedCount = look.snapshots.count - found.count
    }

    enum Choice { case selected, saved }

    func recipients(_ choice: Choice) -> Set<String> {
        switch choice {
        case .selected: return Set(overlap)
        case .saved: return Set(saved)
        }
    }
}

enum RoomCanvasSheet: CaseIterable, Equatable {
    case composer, addLights, live, settings, looks, roomStatus, savedLook
}

/// Where a compact window (iPhone, narrow iPad) is, past the room list.
/// Wide windows show the same two things in the split view's detail column.
enum RoomCanvasRoute: Hashable {
    case room
    case light
}

// MARK: - Session

/// View state for the foreground room session. Desired and observed fixture
/// state remain in `LightManager`; this store only remembers where the person
/// is looking and which direct-manipulation tool is open.
@MainActor
final class RoomCanvasSessionStore: ObservableObject {
    @Published var selectedRoomID: UUID?
    @Published private(set) var target: RoomTarget = .wholeRoom
    /// The open room's lights that have been found, in room order.
    @Published private(set) var availableIDs: [String] = []
    /// Touch only: taps add and remove lights instead of focusing one.
    @Published private(set) var isSelecting = false
    /// Orbs can be dragged. Off by default on touch, where a drag that starts
    /// on an orb has to scroll the page.
    @Published var isArranging = false
    @Published var showingComposer = false
    @Published var showingAddOrRepair = false
    @Published var showingLive = false
    @Published var showingSettings = false
    @Published var showingLooks = false
    @Published var showingSavedLook = false
    @Published private(set) var savedLookPlan: SavedLookPlan?
    @Published var showingRoomStatus = false
    /// The Look open in the composer for editing; nil composes a new one.
    @Published var editingLookID: UUID?
    /// The light whose page is open in the detail column, replacing the
    /// Room Stage until the person goes back.
    @Published private(set) var editorDeviceID: String?
    /// The last page opened, so Back has something to slide away.
    private(set) var lastOpenedLightID: String?
    /// The compact window's navigation stack. The room and light it shows come
    /// from `selectedRoomID` and `editorDeviceID`, so rotating into a split
    /// view and back lands on the same thing.
    @Published private(set) var compactPath: [RoomCanvasRoute] = []
    /// "Save current as a Look" prompt, owned by the shell so ⌘S works
    /// whether the Room Stage or a Light Page is showing.
    @Published var namingCurrentLook = false
    /// Height of the compact room's pinned controls, so notices clear them.
    @Published var bottomChromeHeight: CGFloat = 0
    /// A sheet waiting for a sibling sheet to finish dismissing.
    private(set) var pendingSheet: RoomCanvasSheet?
    private var selectionRoomID: UUID?

    /// The lights the target resolves to right now. Assigning is an explicit
    /// choice, so assigning an empty set means none.
    var selectedFixtureIDs: Set<String> {
        get {
            switch target {
            case .wholeRoom: return Set(availableIDs)
            case .lights(let ids): return ids
            }
        }
        set { target = .lights(newValue) }
    }

    // MARK: Sheets

    /// The sheet on screen, if any. The shell hangs sibling sheets off one
    /// view; only one can be presented at a time.
    var presentedSheet: RoomCanvasSheet? { RoomCanvasSheet.allCases.first(where: isShowing) }

    func isShowing(_ sheet: RoomCanvasSheet) -> Bool {
        switch sheet {
        case .composer: return showingComposer
        case .addLights: return showingAddOrRepair
        case .live: return showingLive
        case .settings: return showingSettings
        case .looks: return showingLooks
        case .savedLook: return showingSavedLook
        case .roomStatus: return showingRoomStatus
        }
    }

    func setShowing(_ sheet: RoomCanvasSheet, _ value: Bool) {
        switch sheet {
        case .composer: showingComposer = value
        case .addLights: showingAddOrRepair = value
        case .live: showingLive = value
        case .settings: showingSettings = value
        case .looks: showingLooks = value
        case .savedLook: showingSavedLook = value
        case .roomStatus: showingRoomStatus = value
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
        for other in RoomCanvasSheet.allCases where other != sheet && isShowing(other) { setShowing(other, false) }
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

    // MARK: Saved Looks

    func plan(for look: LightingScene, manager: LightManager) -> SavedLookPlan? {
        SavedLookPlan(look: look, rooms: manager.rooms, currentID: selectedRoomID,
                      target: target, available: Set(manager.devices.map(\.id)))
    }

    func review(_ look: LightingScene, manager: LightManager) {
        guard let plan = plan(for: look, manager: manager) else {
            manager.publishError("Choose a light first and make sure this Look has lights in an available room.")
            return
        }
        savedLookPlan = plan
        present(.savedLook)
    }

    func apply(_ reviewed: SavedLookPlan, choice: SavedLookPlan.Choice, manager: LightManager) {
        let ids = reviewed.recipients(choice)
        guard !ids.isEmpty, let look = manager.scenes.first(where: { $0.id == reviewed.look.id }),
              plan(for: look, manager: manager) == reviewed,
              let room = manager.rooms.first(where: { $0.id == reviewed.roomID }) else {
            manager.publishError("The Look or its lights changed. Review the selection again.")
            return
        }
        // The whole room stays the whole room, lights that answer later
        // included. Only lights the person chose give way to the ones they
        // approved here.
        let keepsWholeRoom = target == .wholeRoom
        if reviewed.changesRoom || editorDeviceID != nil || compactPath.isEmpty {
            select(room, devices: manager.devices(in: room))
        }
        endSelecting()
        if !keepsWholeRoom { selectedFixtureIDs = ids }
        manager.applyLook(look, deviceIDs: ids)
    }

    // MARK: Navigation

    /// Opens a room. Room taps, setup's Open room, the Sample Room and the
    /// menu bar all come through here, so they all land in the same place.
    func select(_ room: Room, devices: [LightDevice]) {
        let known = Set(devices.map(\.id))
        selectedRoomID = room.id
        selectionRoomID = room.id
        availableIDs = room.lightIDs.filter(known.contains)
        target = .wholeRoom
        isSelecting = false
        isArranging = false
        editorDeviceID = nil
        compactPath = [.room]
    }

    @discardableResult
    func select(roomID: UUID, rooms: [Room], devices: [LightDevice]) -> Bool {
        guard let room = rooms.first(where: { $0.id == roomID }) else { return false }
        select(room, devices: devices.filter { room.lightIDs.contains($0.id) })
        return true
    }

    /// Opens a light's page and keeps the controls aimed at that light, so
    /// the composer and Identify follow Prev / Next.
    func openLightPage(_ id: String) {
        editorDeviceID = id
        lastOpenedLightID = id
        target = .lights([id])
        isSelecting = false
        if compactPath != [.room, .light] { compactPath = [.room, .light] }
    }

    /// Back to the room. Only navigation: what the page's controls already
    /// did stays, and an unapplied draft is kept by its painter.
    func closeLightPage() {
        editorDeviceID = nil
        if compactPath.contains(.light) { compactPath = [.room] }
    }

    /// The system Back button or edge swipe changed the compact stack.
    func setCompactPath(_ path: [RoomCanvasRoute]) {
        if !path.contains(.light), editorDeviceID != nil { editorDeviceID = nil }
        if path.isEmpty {
            if isSelecting { isSelecting = false }
            if isArranging { isArranging = false }
            // The list shows no selection, so one left behind here could only
            // block a saved Look without saying why. Opening a room starts
            // from the whole room as well.
            if target != .wholeRoom { target = .wholeRoom }
        }
        if compactPath != path { compactPath = path }
    }

    // MARK: Target

    /// A click, tap or keyboard activation focuses one fixture. Explicit
    /// membership edits start an empty group when the room is implicit.
    func chooseLight(_ id: String, extending: Bool) {
        tapLight(id, focuses: !extending || target == .wholeRoom)
    }

    func tapLight(_ id: String, focuses: Bool) {
        if focuses, !isSelecting {
            target = .lights([id])
        } else {
            var ids = selectedFixtureIDs
            if ids.contains(id) { ids.remove(id) } else { ids.insert(id) }
            target = .lights(ids)
        }
    }

    func targetWholeRoom() {
        target = .wholeRoom
        isSelecting = false
    }

    func selectAll() { target = .lights(Set(availableIDs)) }

    func selectNone() { target = .lights([]) }

    func invertSelection() {
        target = .lights(RoomWorkspaceSelection.inverted(selected: selectedFixtureIDs, available: availableIDs))
    }

    /// Starts from what was already chosen. The untouched whole-room default
    /// starts empty, so the first tap picks a light instead of dropping one.
    func beginSelecting() {
        isSelecting = true
        isArranging = false
        if target == .wholeRoom { target = .lights([]) }
    }

    func endSelecting() { isSelecting = false }

    func reconcile(rooms: [Room], devices: [LightDevice]) {
        if selectedRoomID == nil || !rooms.contains(where: { $0.id == selectedRoomID }) {
            // The open room is gone. A compact window goes back to the list
            // rather than quietly showing a different room in its place.
            if selectedRoomID != nil, !compactPath.isEmpty { compactPath = [] }
            selectedRoomID = rooms.first?.id
        }
        guard let room = rooms.first(where: { $0.id == selectedRoomID }) else {
            if !availableIDs.isEmpty { availableIDs = [] }
            if target != .wholeRoom { target = .wholeRoom }
            if editorDeviceID != nil { closeLightPage() }
            selectionRoomID = nil
            return
        }
        let knownIDs = Set(devices.map(\.id))
        let available = room.lightIDs.filter(knownIDs.contains)
        if availableIDs != available { availableIDs = available }
        if selectionRoomID != room.id {
            target = .wholeRoom
            selectionRoomID = room.id
        } else if case .lights(let ids) = target {
            let kept = RoomWorkspaceSelection.reconciled(selected: ids, available: available)
            if kept != ids { target = .lights(kept) }
        }
        if let editorDeviceID, !available.contains(editorDeviceID) { closeLightPage() }
    }
}
