import Foundation

/// A deleted room or Look, kept so it can be put back long after the Undo
/// message has gone.
struct DeletedItem: Codable, Equatable, Identifiable {
    let id: UUID
    let deletedAt: Date
    /// Where it stood in its list.
    let position: Int
    var room: Room?
    var look: LightingScene?

    static let limit = 20

    init(room: Room, position: Int, deletedAt: Date = Date()) {
        id = UUID()
        self.room = room
        self.position = position
        self.deletedAt = deletedAt
    }

    init(look: LightingScene, position: Int, deletedAt: Date = Date()) {
        id = UUID()
        self.look = look
        self.position = position
        self.deletedAt = deletedAt
    }

    var name: String { room?.name ?? look?.name ?? "Deleted item" }
    var kind: String { room == nil ? "Look" : "Room" }
    var lightCount: Int { room?.lightIDs.count ?? look?.snapshots.count ?? 0 }
}

/// What a backup file holds, or why it can't be used, before and after it is
/// restored. Shown on the Backup page until the next one.
struct ConfigurationImportReport: Equatable {
    enum Outcome: Equatable {
        /// Read and understood; nothing replaced yet.
        case ready
        case restored
        case cancelled
        case unreadable
        case newerVersion(Int)
        case notSaved(String)
    }

    let fileName: String
    var outcome: Outcome
    var rooms = 0
    var looks = 0
    /// Saved lights in the file that are known here now, and those that aren't.
    var matchedLights = 0
    var missingLights = 0

    var succeeded: Bool { outcome == .restored }

    var title: String {
        switch outcome {
        case .ready: return "\u{201C}\(fileName)\u{201D} can be restored"
        case .restored: return "Restored \u{201C}\(fileName)\u{201D}"
        case .cancelled: return "Restore cancelled"
        case .unreadable: return "\u{201C}\(fileName)\u{201D} isn\u{2019}t a LumenDesk backup"
        case .newerVersion: return "\u{201C}\(fileName)\u{201D} is from a newer LumenDesk"
        case .notSaved: return "Couldn\u{2019}t restore \u{201C}\(fileName)\u{201D}"
        }
    }

    var detail: String {
        switch outcome {
        case .ready, .restored: return contents
        case .cancelled: return "Your rooms and Looks are unchanged."
        case .unreadable: return "The file is damaged or isn\u{2019}t a Rooms & Looks backup. Nothing was changed."
        case .newerVersion(let version):
            return "It uses backup format \(version), which this version can\u{2019}t read. Update LumenDesk, then try again. Nothing was changed."
        case .notSaved(let reason): return "\(reason) Your rooms and Looks are unchanged."
        }
    }

    private var contents: String {
        let total = matchedLights + missingLights
        let what = "\(rooms) room\(rooms == 1 ? "" : "s"), \(looks) Look\(looks == 1 ? "" : "s")"
        guard total > 0 else { return "\(what), no saved lights." }
        if missingLights == 0 { return "\(what). All \(total) saved light\(total == 1 ? " is" : "s are") known here." }
        return "\(what). \(matchedLights) of \(total) saved lights known here; \(missingLights) not found yet, and kept in their rooms."
    }
}
