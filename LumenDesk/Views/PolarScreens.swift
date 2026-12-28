import SwiftUI

// MARK: - Polar mark

/// The app's mark in SwiftUI: seven lit hexagon panels in the blue → mint →
/// amber gradient of the app icon. Used in the sidebar and empty states.
struct LumenHexMark: View {
    var size: CGFloat = 28

    /// Axial offsets of the seven-panel cluster, as fractions of the mark.
    private static let cells: [(x: CGFloat, y: CGFloat, color: Color)] = [
        (0.50, 0.50, Polar.mint),
        (0.50, 0.17, Polar.accent),
        (0.79, 0.33, Polar.select),
        (0.79, 0.67, Polar.mint),
        (0.50, 0.83, Polar.amber),
        (0.21, 0.67, Polar.amber),
        (0.21, 0.33, Polar.accent)
    ]

    var body: some View {
        ZStack {
            ForEach(Array(Self.cells.enumerated()), id: \.offset) { _, cell in
                PolarHexagon()
                    .fill(cell.color)
                    .frame(width: size * 0.36, height: size * 0.31)
                    .shadow(color: cell.color.opacity(0.7), radius: size * 0.08)
                    .position(x: size * cell.x, y: size * cell.y)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// Up to four dots in a Look's captured colours.
struct LookSwatchDots: View {
    let look: LightingScene

    private var colors: [Color] {
        look.snapshots.values
            .filter(\.isOn)
            .sorted { $0.hue < $1.hue }
            .prefix(4)
            .map { Color(hue: $0.hue, saturation: $0.saturation, brightness: 1) }
    }

    var body: some View {
        HStack(spacing: -3) {
            if colors.isEmpty {
                Circle().fill(Polar.raised).frame(width: 10, height: 10)
            }
            ForEach(Array(colors.enumerated()), id: \.offset) { _, color in
                Circle()
                    .fill(color)
                    .frame(width: 10, height: 10)
                    .overlay(Circle().stroke(Polar.deck, lineWidth: 1.5))
            }
        }
        .accessibilityHidden(true)
    }
}

// MARK: - Looks library

/// The Looks window from the Polar "Looks" artboard: every saved Look that
/// touches this room as a lit card, plus the everyday templates. Applying
/// uses the same LightManager calls as the room's Look shelf.
struct LooksLibraryView: View {
    @EnvironmentObject private var manager: LightManager
    @Environment(\.dismiss) private var dismiss
    let room: Room
    /// Who applying something here changes.
    var target: RoomTarget = .wholeRoom
    let compose: () -> Void
    /// Opens a saved Look in the composer.
    var edit: ((LightingScene) -> Void)? = nil
    @State private var showingHistoryFor: LightingScene? = nil

    private var lights: [LightDevice] { manager.devices(in: room) }
    private var ids: Set<String> { target.deviceIDs(in: lights.map(\.id)) }
    private var targetTitle: String {
        target.title(names: Dictionary(lights.map { ($0.id, $0.label) }, uniquingKeysWith: { first, _ in first }),
                     available: lights.map(\.id))
    }
    private var roomLooks: [LightingScene] {
        let members = Set(room.lightIDs)
        return manager.scenes.filter { !Set($0.snapshots.keys).isDisjoint(with: members) }
    }

    private let columns = [GridItem(.adaptive(minimum: 200), spacing: PolarSpacing.md)]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            PolarSheetHeader(title: "Looks \u{2014} \(room.name)",
                             detail: ids.isEmpty
                                 ? "No lights are selected, so nothing here can be applied."
                                 : "Applying here changes \(targetTitle).") { dismiss() }

            ScrollView {
                VStack(alignment: .leading, spacing: PolarSpacing.lg) {
                    Button(action: compose) {
                        Label("Compose Look", systemImage: "paintpalette")
                    }
                    .buttonStyle(PolarButtonStyle(kind: .prominent))
                    .keyboardShortcut("n", modifiers: [.command, .shift])
                    if !roomLooks.isEmpty {
                        PolarSectionLabel("Library")
                        LazyVGrid(columns: columns, spacing: PolarSpacing.md) {
                            ForEach(roomLooks) { look in
                                let reached = ids.intersection(look.snapshots.keys).count
                                lookCard(name: look.name,
                                         detail: reached == 0
                                             ? "None of the selected lights"
                                             : "Changes \(reached) light\(reached == 1 ? "" : "s") in \(room.name)",
                                         colors: colors(of: look)) {
                                    manager.applyLook(look, deviceIDs: ids)
                                }
                                .disabled(reached == 0)
                                .contextMenu { lookActions(look) }
                                .overlay(alignment: .topTrailing) {
                                    Menu { lookActions(look) } label: {
                                        Image(systemName: "ellipsis.circle.fill")
                                            .font(.polarUI(17))
                                            .foregroundStyle(Polar.chalk)
                                            .lumenInteractiveTarget()
                                    }
                                    .menuIndicator(.hidden)
                                    .fixedSize()
                                    .accessibilityLabel("Actions for \(look.name)")
                                }
                            }
                        }
                    }
                    PolarSectionLabel("Everyday")
                    LazyVGrid(columns: columns, spacing: PolarSpacing.md) {
                        ForEach(RoomLookTemplate.everyday) { template in
                            if let theme = LightingCatalog.theme(withID: template.themeID) {
                                lookCard(name: template.name,
                                         detail: theme.name,
                                         colors: theme.colors.prefix(4).map(\.color),
                                         symbol: template.symbol) {
                                    manager.applyTheme(theme, deviceIDs: ids, in: .room(room.id))
                                }
                                .disabled(ids.isEmpty)
                            }
                        }
                    }
                }
                .padding(PolarSpacing.lg)
            }
        }
        .background(Polar.stage)
        .foregroundStyle(Polar.chalk)
        .sheetFrame(minWidth: 640, idealWidth: 860, minHeight: 480, idealHeight: 620)
        .sheet(item: $showingHistoryFor) { look in
            LookHistoryView(lookID: look.id).environmentObject(manager)
        }
        .managedActionConfirmations(manager)
    }

    @ViewBuilder
    private func lookActions(_ look: LightingScene) -> some View {
        if let edit {
            Button("Edit in Composer\u{2026}") { edit(look) }
        }
        Button("Duplicate Look") { manager.duplicateLook(look.id) }
        if !manager.revisions(for: look.id).isEmpty {
            Button("Previous versions\u{2026}") { showingHistoryFor = look }
        }
        Button("Delete Look", role: .destructive) { manager.deleteScene(look.id) }
    }

    private func colors(of look: LightingScene) -> [Color] {
        let members = Set(room.lightIDs)
        let lit = look.snapshots.filter { members.contains($0.key) && $0.value.isOn }.values
        let sorted = lit.sorted { $0.hue < $1.hue }.prefix(4)
        let mapped = sorted.map { Color(hue: $0.hue, saturation: $0.saturation, brightness: 1) }
        return mapped.isEmpty ? [Polar.raised] : Array(mapped)
    }

    private func lookCard(name: String, detail: String, colors: [Color], symbol: String? = nil,
                          apply: @escaping () -> Void) -> some View {
        Button(action: apply) {
            VStack(alignment: .leading, spacing: PolarSpacing.sm) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Polar.stage)
                    ForEach(Array(colors.enumerated()), id: \.offset) { index, color in
                        Circle()
                            .fill(RadialGradient(colors: [color.opacity(0.95), color.opacity(0)],
                                                 center: .center, startRadius: 2, endRadius: 46))
                            .frame(width: 92, height: 92)
                            .offset(x: CGFloat(index) * 36 - CGFloat(colors.count - 1) * 18,
                                    y: index.isMultiple(of: 2) ? -6 : 8)
                    }
                    if let symbol {
                        Image(systemName: symbol)
                            .font(.polarUI(18, weight: .semibold))
                            .foregroundStyle(Color.white.opacity(0.85))
                    }
                }
                .frame(height: 96)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                Text(name)
                    .font(.polarDisplay(16, weight: .semibold))
                    .lineLimit(1)
                Text(detail)
                    .font(.polarUI(12))
                    .foregroundStyle(Polar.meter)
                    .lineLimit(1)
            }
            .padding(PolarSpacing.sm)
            .background(Polar.desk, in: RoundedRectangle(cornerRadius: Polar.radiusCard, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Polar.radiusCard, style: .continuous)
                .stroke(Polar.rule, lineWidth: 1))
            .shadow(color: (colors.first ?? .clear).opacity(0.18), radius: 16)
            .contentShape(RoundedRectangle(cornerRadius: Polar.radiusCard, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Apply \(name)")
        .accessibilityHint(detail)
    }
}

// MARK: - Previous versions of a Look

/// Every version of a Look saved over, newest first, and the way back to one.
struct LookHistoryView: View {
    @EnvironmentObject private var manager: LightManager
    @Environment(\.dismiss) private var dismiss
    let lookID: UUID

    var body: some View {
        let look = manager.scenes.first { $0.id == lookID }
        let revisions = manager.revisions(for: lookID)
        VStack(spacing: 0) {
            PolarSheetHeader(title: "Previous versions",
                             detail: look.map { "Of \u{201C}\($0.name)\u{201D}. Going back to one changes the saved Look, not your lights." }) { dismiss() }
            ScrollView {
                VStack(spacing: 10) {
                    if revisions.isEmpty {
                        Text("No earlier versions.").font(.polarUI(13)).foregroundStyle(Polar.meter)
                    }
                    ForEach(revisions) { revision in
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(revision.name).font(.polarUI(14, weight: .semibold))
                                Text("\(revision.savedAt.formatted(date: .abbreviated, time: .shortened)) \u{00B7} \(revision.snapshots.count) light\(revision.snapshots.count == 1 ? "" : "s")")
                                    .font(.polarUI(12))
                                    .foregroundStyle(Polar.meter)
                            }
                            Spacer(minLength: 8)
                            Button("Use this version") {
                                if manager.restoreSceneRevision(revision) { dismiss() }
                            }
                            .buttonStyle(PolarButtonStyle(kind: .quiet, compact: true))
                            .accessibilityLabel("Use the version from \(revision.savedAt.formatted(date: .abbreviated, time: .shortened))")
                        }
                        .polarPanel(fill: Polar.desk, radius: Polar.radiusCard, padding: 12)
                    }
                }
                .padding(PolarSpacing.md)
            }
        }
        .background(Polar.stage)
        .foregroundStyle(Polar.chalk)
        .sheetFrame(minWidth: 420, idealWidth: 480, minHeight: 320, idealHeight: 460)
        .managedActionConfirmations(manager)
    }
}
