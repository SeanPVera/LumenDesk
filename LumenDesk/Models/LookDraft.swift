import SwiftUI
import Foundation

// MARK: - Look Composer draft
//
// The per-fixture table in the Polar Look Composer edits one row per light:
// whether it is in the Look, whether it is on, the colour it holds and its
// level. Rows are plain values, so the table, the stage preview and Save all
// read the same draft, and the rules below are unit-tested without a window.

struct LookDraftRow: Identifiable, Equatable {
    let id: String          // LightDevice.id
    var included: Bool
    /// On or off in the Look. Independent of `level`, so an off light keeps
    /// the level it comes back at, and recolouring it does not switch it on.
    var isOn: Bool = true
    var rgb: UInt32         // 0xRRGGBB
    var level: Double       // 0.01...1
    /// The Look holds a segment, zone or panel layout for this light.
    var hasLayout: Bool = false
    /// The person agreed to replace that layout with one colour.
    var replacesLayout: Bool = false

    init(id: String, included: Bool, isOn: Bool = true, rgb: UInt32, level: Double,
         hasLayout: Bool = false, replacesLayout: Bool = false) {
        self.id = id
        self.included = included
        self.isOn = isOn
        self.rgb = rgb
        self.level = level
        self.hasLayout = hasLayout
        self.replacesLayout = replacesLayout
    }

    /// A layout this draft still promises to keep.
    var keepsLayout: Bool { hasLayout && !replacesLayout }

    var color: Color {
        Color(.sRGB,
              red: Double((rgb >> 16) & 0xFF) / 255,
              green: Double((rgb >> 8) & 0xFF) / 255,
              blue: Double(rgb & 0xFF) / 255,
              opacity: 1)
    }

    var hex: String { String(format: "#%06X", rgb) }
}

extension DeviceSnapshot {
    /// Whether this holds something one colour would flatten: segments, zones,
    /// a panel design, or a scene stored on a Nanoleaf controller.
    var hasSpatialLayout: Bool {
        segments != nil || matrix != nil || nanoleafDesign != nil || nanoleafAppearance?.effect != nil
    }
}

/// Which lights a composition may touch. This is where the Look is aimed, not
/// a filter on the list: a light outside it is not previewed, not counted and
/// not drawn, whatever its row says.
enum LookOutputScope: Equatable {
    case thisRoom
    case allRooms
}

enum LookDraftBuilder {
    static let minimumLevel = 0.01

    /// Packs 0–1 components as 0xRRGGBB.
    static func rgb(red: Double, green: Double, blue: Double) -> UInt32 {
        func byte(_ v: Double) -> UInt32 { UInt32((min(max(v.isFinite ? v : 0, 0), 1) * 255).rounded()) }
        return (byte(red) << 16) | (byte(green) << 8) | byte(blue)
    }

    static func rgb(hue: Double, saturation: Double) -> UInt32 {
        let h = (hue.isFinite ? hue - floor(hue) : 0) * 6
        let s = min(max(saturation.isFinite ? saturation : 0, 0), 1)
        let sector = Int(h) % 6
        let f = h - floor(h)
        let p = 1 - s, q = 1 - s * f, t = 1 - s * (1 - f)
        let (r, g, b): (Double, Double, Double)
        switch sector {
        case 0: (r, g, b) = (1, t, p)
        case 1: (r, g, b) = (q, 1, p)
        case 2: (r, g, b) = (p, 1, t)
        case 3: (r, g, b) = (p, q, 1)
        case 4: (r, g, b) = (t, p, 1)
        default: (r, g, b) = (1, p, q)
        }
        return rgb(red: r, green: g, blue: b)
    }

    /// Hue and saturation (0–1) of a packed colour, for `DeviceSnapshot`.
    static func hueSaturation(_ rgb: UInt32) -> (hue: Double, saturation: Double) {
        let r = Double((rgb >> 16) & 0xFF) / 255
        let g = Double((rgb >> 8) & 0xFF) / 255
        let b = Double(rgb & 0xFF) / 255
        let maxV = max(r, g, b), minV = min(r, g, b)
        let delta = maxV - minV
        guard maxV > 0, delta > 0 else { return (0, 0) }
        var hue: Double
        if maxV == r { hue = (g - b) / delta }
        else if maxV == g { hue = 2 + (b - r) / delta }
        else { hue = 4 + (r - g) / delta }
        hue /= 6
        if hue < 0 { hue += 1 }
        return (hue, delta / maxV)
    }

    /// Rows for an existing Look: lights it covers are included with their
    /// saved power, colour and level; the rest start excluded as they are now.
    static func rows(editing look: LightingScene, lights: [LightDevice]) -> [LookDraftRow] {
        lights.map { light in
            if let snap = look.snapshots[light.id] {
                return LookDraftRow(id: light.id, included: true, isOn: snap.isOn,
                                    rgb: rgb(hue: snap.hue, saturation: snap.saturation),
                                    level: max(minimumLevel, snap.brightness),
                                    hasLayout: snap.hasSpatialLayout)
            }
            let c = light.color.rgbComponents
            return LookDraftRow(id: light.id, included: false, isOn: light.isOn,
                                rgb: rgb(red: c.r, green: c.g, blue: c.b),
                                level: max(minimumLevel, light.brightness))
        }
    }

    /// Rows seeded from a palette: colours cycle through the lights in room
    /// order. Only lights in `included` start in the Look, and a light that is
    /// off now starts off, so composing never decides to switch one on.
    static func rows(palette colors: [UInt32], level: Double, lights: [LightDevice],
                     included: Set<String>) -> [LookDraftRow] {
        lights.enumerated().map { index, light in
            LookDraftRow(id: light.id,
                         included: included.contains(light.id),
                         isOn: light.isOn,
                         rgb: colors.isEmpty ? 0xFFFFFF : colors[index % colors.count],
                         level: max(minimumLevel, min(1, level)))
        }
    }

    /// Re-colours the rows in `ids` from a palette, keeping each row's power
    /// and level. A row that still keeps its layout is left alone.
    static func repaint(_ rows: [LookDraftRow], palette colors: [UInt32], in ids: Set<String>) -> [LookDraftRow] {
        guard !colors.isEmpty else { return rows }
        var paletteIndex = 0
        return rows.map { row in
            guard row.included, ids.contains(row.id), !row.keepsLayout else { return row }
            var copy = row
            copy.rgb = colors[paletteIndex % colors.count]
            paletteIndex += 1
            return copy
        }
    }

    // MARK: Scope

    /// The composer keeps one row per light in every room for the whole
    /// session, so changing scope never resets a row.
    static func isInScope(_ row: LookDraftRow, scope: LookOutputScope, roomLightIDs: Set<String>) -> Bool {
        scope == .allRooms || roomLightIDs.contains(row.id)
    }

    /// The rows the Look will actually act on. Counts, the stage, preview and
    /// Save all use these.
    static func activeRows(_ rows: [LookDraftRow], scope: LookOutputScope, roomLightIDs: Set<String>) -> [LookDraftRow] {
        rows.filter { $0.included && isInScope($0, scope: scope, roomLightIDs: roomLightIDs) }
    }

    /// Ticked rows the current scope leaves out.
    static func outOfScopeRows(_ rows: [LookDraftRow], scope: LookOutputScope, roomLightIDs: Set<String>) -> [LookDraftRow] {
        rows.filter { $0.included && !isInScope($0, scope: scope, roomLightIDs: roomLightIDs) }
    }

    // MARK: Snapshots

    /// Snapshots for `active` rows: exactly what a preview may send.
    ///
    /// When editing an existing Look:
    /// - a row left exactly as it was keeps its original snapshot;
    /// - a row that keeps its layout takes the new power and level but not a
    ///   new colour, so a segment, matrix or panel layout is never flattened
    ///   without the person agreeing to it.
    static func snapshots(_ active: [LookDraftRow], kelvins: [String: Int],
                          original: LightingScene? = nil,
                          originalRows: [LookDraftRow] = []) -> [String: DeviceSnapshot] {
        let before = Dictionary(originalRows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var result: [String: DeviceSnapshot] = [:]
        for row in active where row.included {
            if let original, let kept = original.snapshots[row.id], let opening = before[row.id] {
                if opening == row {
                    result[row.id] = kept
                    continue
                }
                if !row.replacesLayout, opening.rgb == row.rgb || kept.hasSpatialLayout {
                    var adjusted = kept
                    adjusted.isOn = row.isOn
                    adjusted.brightness = max(minimumLevel, min(1, row.level))
                    // Per-zone LIFX layouts carry brightness in every zone and
                    // are applied without a master level, so the new level is
                    // scaled into the zones, keeping their relative levels.
                    if let matrix = kept.matrix {
                        adjusted.matrix = scaledMatrix(matrix, from: opening.level, to: adjusted.brightness)
                    }
                    result[row.id] = adjusted
                    continue
                }
            }
            let hs = hueSaturation(row.rgb)
            result[row.id] = DeviceSnapshot(isOn: row.isOn,
                                            brightness: max(minimumLevel, min(1, row.level)),
                                            hue: hs.hue, saturation: hs.saturation,
                                            kelvin: kelvins[row.id] ?? 3500)
        }
        return result
    }

    /// What Save writes: the active rows, plus every saved light this session
    /// could not show or was told to leave alone. Editing one room's part of a
    /// Look must not drop the lights it holds elsewhere.
    static func savedSnapshots(_ rows: [LookDraftRow], scope: LookOutputScope, roomLightIDs: Set<String>,
                               kelvins: [String: Int], original: LightingScene? = nil,
                               originalRows: [LookDraftRow] = []) -> [String: DeviceSnapshot] {
        var result = snapshots(activeRows(rows, scope: scope, roomLightIDs: roomLightIDs),
                               kelvins: kelvins, original: original, originalRows: originalRows)
        for (id, snap) in keptElsewhere(rows, scope: scope, roomLightIDs: roomLightIDs, original: original) {
            result[id] = snap
        }
        return result
    }

    /// Saved lights kept as they were: not found, in no room, or outside a
    /// this-room scope.
    static func keptElsewhere(_ rows: [LookDraftRow], scope: LookOutputScope, roomLightIDs: Set<String>,
                              original: LightingScene?) -> [String: DeviceSnapshot] {
        guard let original else { return [:] }
        let editable = Set(rows.filter { isInScope($0, scope: scope, roomLightIDs: roomLightIDs) }.map(\.id))
        return original.snapshots.filter { !editable.contains($0.key) }
    }

    // MARK: Per-zone level

    /// Scales every used zone of a LIFX matrix (Luna's 26 zones, Tiles,
    /// Candles) by `newLevel / oldLevel`, so a level-only edit changes how
    /// bright the layout is without changing its shape:
    /// - zones at zero stay at zero (they are dark by design);
    /// - the factor is capped so the brightest zone reaches at most 100 %,
    ///   which keeps every zone's level relative to the others;
    /// - Set64 always carries 64 values, but only the first `width × height`
    ///   are the fixture's; the rest belong to the firmware and are kept.
    static func scaledMatrix(_ matrix: LIFXMatrixState, from oldLevel: Double, to newLevel: Double) -> LIFXMatrixState {
        let used = min(matrix.colors.count, max(0, matrix.width * matrix.height))
        guard used > 0, oldLevel.isFinite, newLevel.isFinite else { return matrix }
        var factor = max(0, newLevel) / max(minimumLevel, oldLevel)
        let brightest = matrix.colors.prefix(used).map(\.brightness).max() ?? 0
        guard brightest > 0 else { return matrix }
        factor = min(factor, 65_535 / Double(brightest))
        var scaled = matrix
        for index in 0..<used {
            let current = Double(matrix.colors[index].brightness)
            guard current > 0 else { continue }
            let next = max(1, min(65_535, (current * factor).rounded()))
            scaled.colors[index].brightness = UInt16(next)
        }
        return scaled
    }

    /// "Evening copy", "Evening copy 2", … never colliding with `existing`.
    static func copyName(for name: String, existing: [String]) -> String {
        let taken = Set(existing.map { $0.lowercased() })
        let base = "\(name) copy"
        if !taken.contains(base.lowercased()) { return base }
        var n = 2
        while taken.contains("\(base) \(n)".lowercased()) { n += 1 }
        return "\(base) \(n)"
    }

    // MARK: Sidebar Looks

    /// The room a sidebar Look applies to: the open room when the Look
    /// covers any of its fixtures, otherwise the room holding most of the
    /// Look's fixtures (sidebar order breaks ties). Nil when no room has
    /// one of its fixtures.
    static func room(for look: LightingScene, rooms: [Room], preferring currentID: UUID?) -> Room? {
        let lookIDs = Set(look.snapshots.keys)
        if let current = rooms.first(where: { $0.id == currentID }),
           !lookIDs.isDisjoint(with: current.lightIDs) {
            return current
        }
        var best: (room: Room, count: Int)? = nil
        for room in rooms {
            let count = lookIDs.intersection(room.lightIDs).count
            if count > 0, count > (best?.count ?? 0) { best = (room, count) }
        }
        return best?.room
    }
}

// MARK: - Who a preview may reach

/// The lights one composer preview may show itself on: the ones the room's
/// controls were aimed at, and any the person has since agreed to by name.
/// The rest of the draft waits, whatever is ticked while the preview runs.
struct PreviewConsent: Equatable {
    private(set) var allowed: Set<String>
    /// Said no once. The preview goes on without those lights, and doesn't
    /// ask again until it is turned off and on.
    private(set) var declined = false

    init(opening: Set<String> = []) { allowed = opening }

    /// Lights in the draft the preview is leaving alone.
    func heldBack(from active: Set<String>) -> Set<String> { active.subtracting(allowed) }

    func mustAsk(about active: Set<String>) -> Bool { !declined && !heldBack(from: active).isEmpty }

    mutating func approve(_ ids: Set<String>) { allowed.formUnion(ids) }

    mutating func decline() { declined = true }
}

// MARK: - One composition

/// Everything the composer has been told and nobody has saved: the rows, who
/// they are aimed at, the name and the palette they started from. Changing it
/// touches no light and no saved Look.
struct LookComposition: Equatable {
    var rows: [LookDraftRow]
    var name: String
    var scope: LookOutputScope
    /// The palette the rows were last coloured from, for the picker's tick.
    private(set) var paletteID: String?
    let roomLightIDs: Set<String>
    let original: LightingScene?
    private let opening: Opening
    /// The name the palette gave, so a name the person typed is never replaced.
    private var paletteName: String?

    /// What Revert goes back to: all of it, not only the rows.
    private struct Opening: Equatable {
        let rows: [LookDraftRow]
        let name: String
        let scope: LookOutputScope
        let paletteID: String?
        let paletteName: String?
    }

    /// A new Look, starting with the lights the room's controls were aimed at.
    init(palette: ComposerPalette?, lights: [LightDevice], roomLightIDs: Set<String>, included: Set<String>) {
        let rows = LookDraftBuilder.rows(palette: palette?.rgbColors ?? [], level: palette?.theme.brightness ?? 0.62,
                                         lights: lights, included: included.intersection(roomLightIDs))
        self.init(rows: rows, name: palette?.name ?? "New Look", scope: .thisRoom, paletteID: palette?.id,
                  paletteName: palette?.name, roomLightIDs: roomLightIDs, original: nil)
    }

    /// A saved Look. One that holds lights in other rooms opens aimed at all
    /// of them, as it was saved.
    init(editing look: LightingScene, lights: [LightDevice], roomLightIDs: Set<String>) {
        let rows = LookDraftBuilder.rows(editing: look, lights: lights)
        let reachesFurther = rows.contains { $0.included && !roomLightIDs.contains($0.id) }
        self.init(rows: rows, name: look.name, scope: reachesFurther ? .allRooms : .thisRoom, paletteID: nil,
                  paletteName: nil, roomLightIDs: roomLightIDs, original: look)
    }

    private init(rows: [LookDraftRow], name: String, scope: LookOutputScope, paletteID: String?, paletteName: String?,
                 roomLightIDs: Set<String>, original: LightingScene?) {
        self.rows = rows
        self.name = name
        self.scope = scope
        self.paletteID = paletteID
        self.paletteName = paletteName
        self.roomLightIDs = roomLightIDs
        self.original = original
        opening = Opening(rows: rows, name: name, scope: scope, paletteID: paletteID, paletteName: paletteName)
    }

    var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    var hasChanges: Bool {
        rows != opening.rows || name != opening.name || scope != opening.scope || paletteID != opening.paletteID
    }

    /// The lights this Look acts on. The count, the picture, preview and Save
    /// all come from here.
    var activeRows: [LookDraftRow] {
        LookDraftBuilder.activeRows(rows, scope: scope, roomLightIDs: roomLightIDs)
    }
    var activeIDs: Set<String> { Set(activeRows.map(\.id)) }
    /// Something has to be in it: lights chosen here, or ones this edit keeps
    /// elsewhere. Taking one room out of a Look for several is a real edit.
    var canSave: Bool { !trimmedName.isEmpty && (!activeRows.isEmpty || keptCount > 0) }

    /// Rows the list shows for the current scope, ticked or not.
    var listedRows: [LookDraftRow] {
        rows.filter { LookDraftBuilder.isInScope($0, scope: scope, roomLightIDs: roomLightIDs) }
    }

    /// Ticked lights in other rooms that a this-room scope leaves out.
    var leftOut: [LookDraftRow] {
        LookDraftBuilder.outOfScopeRows(rows, scope: scope, roomLightIDs: roomLightIDs)
            .filter { original?.snapshots[$0.id] == nil }
    }

    /// Saved lights this edit does not reach and will not change.
    var keptCount: Int {
        LookDraftBuilder.keptElsewhere(rows, scope: scope, roomLightIDs: roomLightIDs, original: original).count
    }

    mutating func pick(_ palette: ComposerPalette) {
        rows = LookDraftBuilder.repaint(rows, palette: palette.rgbColors, in: activeIDs)
        if original == nil, name == paletteName { name = palette.name }
        paletteID = palette.id
        paletteName = palette.name
    }

    mutating func revert() {
        rows = opening.rows
        name = opening.name
        scope = opening.scope
        paletteID = opening.paletteID
        paletteName = opening.paletteName
    }

    func previewSnapshots(kelvins: [String: Int]) -> [String: DeviceSnapshot] {
        LookDraftBuilder.snapshots(activeRows, kelvins: kelvins, original: original, originalRows: opening.rows)
    }

    func savedSnapshots(kelvins: [String: Int]) -> [String: DeviceSnapshot] {
        LookDraftBuilder.savedSnapshots(rows, scope: scope, roomLightIDs: roomLightIDs, kelvins: kelvins,
                                        original: original, originalRows: opening.rows)
    }
}
