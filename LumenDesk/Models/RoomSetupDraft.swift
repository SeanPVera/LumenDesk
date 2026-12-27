import Foundation

/// Everything Add lights has been told and nobody has committed yet: the
/// lights, the one room they are going to, where they stand and what they are
/// called. The rooms themselves are untouched until `apply` runs, so Cancel,
/// Close and a swipe are all the same thing: throw this away.
struct RoomSetupDraft: Equatable {
    /// Lights to add, in the order they were chosen.
    private(set) var lightIDs: [String] = []
    /// The one destination. Pairing, the room chips and placement all read
    /// and write this, so they cannot disagree.
    var destinationID: UUID?
    /// Rooms created in this session. Only the destination is ever saved.
    private(set) var newRooms: [Room] = []
    private(set) var anchors: [UUID: [String: PlanAnchor]] = [:]
    /// Edited names by light, whether or not Return was pressed.
    private(set) var names: [String: String] = [:]

    // MARK: Editing

    mutating func setIncluded(_ included: Bool, lightID: String) {
        lightIDs.removeAll { $0 == lightID }
        if included { lightIDs.append(lightID) }
    }

    /// Stages a room and makes it the destination.
    @discardableResult
    mutating func addRoom(named name: String, id: UUID = UUID()) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        newRooms.append(Room(id: id, name: trimmed))
        destinationID = id
        return true
    }

    mutating func place(_ lightID: String, at anchor: PlanAnchor) {
        guard let destinationID else { return }
        anchors[destinationID, default: [:]][lightID] = anchor
    }

    mutating func rename(_ lightID: String, to name: String, current: String) {
        if name.trimmingCharacters(in: .whitespacesAndNewlines) == current {
            names[lightID] = nil
        } else {
            names[lightID] = name
        }
    }

    // MARK: Reading

    func roomChoices(existing: [Room]) -> [Room] { existing + newRooms }

    /// The destination as it will be: its lights, plus the new ones, where
    /// they have been put.
    func stagedRoom(existing: [Room]) -> Room? {
        guard let destinationID,
              var room = roomChoices(existing: existing).first(where: { $0.id == destinationID }) else { return nil }
        for id in lightIDs where !room.lightIDs.contains(id) { room.lightIDs.append(id) }
        // Freeze default places now, so adding a light later moves nobody.
        let defaults = PlanLayout.defaultAnchors(count: room.lightIDs.count)
        for (index, id) in room.lightIDs.enumerated() where room.fixtureAnchors[id] == nil {
            room.fixtureAnchors[id] = defaults[index]
        }
        room.fixtureAnchors.merge(anchors[destinationID] ?? [:]) { _, moved in moved }
        return room
    }

    /// Whether finishing would change any room or name.
    func hasChanges(existing: [Room]) -> Bool {
        if !names.isEmpty { return true }
        guard let destinationID else { return !lightIDs.isEmpty }
        if newRooms.contains(where: { $0.id == destinationID }) { return true }
        let current = existing.first { $0.id == destinationID }
        return anchors[destinationID]?.isEmpty == false
            || lightIDs.contains { current?.lightIDs.contains($0) != true }
    }

    /// Why a name can't be used, or a caution about it. Blank is allowed: it
    /// goes back to the name the light reports.
    func nameNote(for lightID: String, others: [(id: String, name: String)]) -> String? {
        guard let name = names[lightID]?.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
        if name.isEmpty { return "Blank uses the name the light reports." }
        let clash = others.contains { other in
            other.id != lightID && (names[other.id] ?? other.name)
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .caseInsensitiveCompare(name) == .orderedSame
        }
        return clash ? "Another light is already called this." : nil
    }

    // MARK: Committing

    /// Writes the whole draft into `state`. The caller saves that in one go,
    /// so the room, its lights, their places and their names all land or none
    /// of them do.
    func apply(to state: inout PersistedApplicationState) {
        guard let staged = stagedRoom(existing: state.rooms) else { return }
        let moving = Set(lightIDs)
        for index in state.rooms.indices where state.rooms[index].id != staged.id {
            state.rooms[index].lightIDs.removeAll(where: moving.contains)
        }
        if let index = state.rooms.firstIndex(where: { $0.id == staged.id }) {
            state.rooms[index] = staged
        } else {
            state.rooms.append(staged)
        }
        PlanLayout.fillMissingFrames(&state.rooms)
        for (id, name) in names {
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            state.customNames[id] = trimmed.isEmpty ? nil : trimmed
        }
    }
}

/// Keeps the rows of a list that is still filling where they first appeared,
/// with new ones at the end. Lights answer over several seconds and are named a
/// moment later; sorted again each time, rows moved under the finger and a tap
/// meant for one light landed on another.
struct FirstSeenOrder: Equatable {
    private(set) var ids: [String] = []

    mutating func add(_ present: [String]) {
        for id in present where !ids.contains(id) { ids.append(id) }
    }

    /// `rows` in the order they were first seen. One not seen yet goes last.
    func arrange<Row: Identifiable>(_ rows: [Row]) -> [Row] where Row.ID == String {
        let place = Dictionary(uniqueKeysWithValues: ids.enumerated().map { ($1, $0) })
        return rows.enumerated()
            .sorted { (place[$0.element.id] ?? ids.count + $0.offset) < (place[$1.element.id] ?? ids.count + $1.offset) }
            .map(\.element)
    }
}
