import SwiftUI
import Foundation

enum LookBrush: String, CaseIterable, Identifiable {
    case original = "Original"
    case spatialWash = "Spatial wash"
    case gradient = "Gradient"
    case exactFixture = "Exact fixture"
    var id: String { rawValue }

    var distribution: ThemeDistribution {
        switch self {
        case .original: return .scattered // unused; applying(to:) returns the source theme
        case .spatialWash: return .wash
        case .gradient: return .gradient
        case .exactFixture: return .alternating
        }
    }

    func applying(to source: LightingTheme) -> LightingTheme {
        switch self {
        case .original:
            return source
        case .spatialWash, .gradient, .exactFixture:
            return LightingTheme(
                id: "\(source.id)-\(id)",
                name: source.name,
                summary: source.summary,
                category: source.category,
                icon: source.icon,
                colors: source.colors,
                brightness: source.brightness,
                distribution: distribution
            )
        }
    }

    var summary: String {
        switch self {
        case .original: return "Keeps the theme\u{2019}s original spread and brightness."
        case .spatialWash: return "One key color fills the room; spatial fixtures hold a quiet secondary tone."
        case .gradient: return "The palette travels through fixture order and across supported surfaces."
        case .exactFixture: return "Choose the exact palette color each selected fixture should hold."
        }
    }
}

struct ComposerPalette: Identifiable {
    let id: String
    let name: String
    let theme: LightingTheme

    var rgbColors: [UInt32] { theme.colors.map { UInt32($0.hex & 0xFFFFFF) } }

    /// The ones offered without opening the full list.
    static var quickPicks: ArraySlice<ComposerPalette> { choices.prefix(14) }

    static let choices: [ComposerPalette] = {
        var values: [ComposerPalette] = []
        values.append(ComposerPalette(
            id: "ember-moss",
            name: "Ember & Moss",
            theme: LightingTheme(
                id: "direction-a-ember-moss",
                name: "Ember & Moss",
                summary: "Warm ember settles into moss and verdigris across the room.",
                category: .nature,
                icon: "leaf.fill",
                colors: [0xEF5F4F, 0xF2A65A, 0x66704A, 0x35A982].map(CatalogColor.init),
                brightness: 0.62,
                distribution: .gradient
            )
        ))
        var seenIDs: Set<String> = ["ember-moss", "direction-a-ember-moss"]
        for theme in LightingCatalog.themes where !seenIDs.contains(theme.id) {
            seenIDs.insert(theme.id)
            values.append(ComposerPalette(id: theme.id, name: theme.name, theme: theme))
        }
        return values
    }()
}

/// Look Composer: one row per light (in the Look or not, on or off, colour,
/// level), a picture of the room, and an explicit Preview switch.
///
/// Preview is off to begin with, and while it is off nothing here reaches a
/// light: every edit changes only the draft. Turned on, it shows the draft
/// through the same path Apply uses, on the lights in the draft and no others.
/// Turning it off or closing puts those lights back.
struct LookComposerView: View {
    @EnvironmentObject private var manager: LightManager
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    let room: Room
    /// Who the room's controls were aimed at when this opened. None stays none.
    let target: RoomTarget
    let editing: LightingScene?

    private enum Saving { case look, copy }

    @State private var draft: LookComposition? = nil
    /// Owns this composer's preview, and is the id a new Look is saved under,
    /// so trying a failed save again can only ever produce one Look.
    @State private var composerID = UUID()
    @State private var copyID = UUID()
    @State private var failure: (saving: Saving, message: String)? = nil
    @State private var savedCopyName: String? = nil
    @State private var showingStage: Bool = false
    @State private var showingPalettes: Bool = false
    @State private var confirmingDiscard: Bool = false
    @State private var reviewingPreview = false
    @State private var previewCandidates: Set<String> = []
    @State private var previewConsent = PreviewConsent()
    @State private var exported: RoomLookBackupDocument? = nil
    @FocusState private var editingName: Bool

    init(room: Room, target: RoomTarget = .wholeRoom, editing: LightingScene? = nil) {
        self.room = room
        self.target = target
        self.editing = editing
    }

    // MARK: Reading

    private var currentRoom: Room { manager.rooms.first(where: { $0.id == room.id }) ?? room }
    private var owner: LookPreviewOwner { .composer(composerID) }
    private var previewOn: Bool { manager.lookPreview?.owner == owner }
    private var kelvins: [String: Int] {
        Dictionary(manager.devices.map { ($0.id, $0.kelvin) }, uniquingKeysWith: { first, _ in first })
    }

    /// Every light in a room, this one's first, then the others in sidebar
    /// order. Each keeps its row for the whole session.
    private var tableLights: [LightDevice] {
        var seen = Set<String>()
        var result: [LightDevice] = []
        let rooms = [currentRoom] + manager.rooms.filter { $0.id != currentRoom.id }
        for room in rooms {
            for light in manager.devices(in: room) where seen.insert(light.id).inserted {
                result.append(light)
            }
        }
        return result
    }

    private func roomOf(_ id: String) -> Room? {
        if currentRoom.lightIDs.contains(id) { return currentRoom }
        return manager.rooms.first { $0.lightIDs.contains(id) }
    }

    private func light(_ id: String) -> LightDevice? { manager.devices.first { $0.id == id } }

    // MARK: Body

    var body: some View {
        GeometryReader { geometry in
            VStack(spacing: 0) {
                if let draft { layout(draft, width: geometry.size.width) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Polar.stage)
        .foregroundStyle(Polar.chalk)
        .font(.polarUI(13))
        .sheetFrame(minWidth: 680, idealWidth: 1040, minHeight: 620, idealHeight: 760)
        .onAppear(perform: load)
        // Only this composer's own preview. One the shelf is running, and
        // anything changed by hand since, is not this sheet's to undo.
        .onDisappear { manager.endPreview(ownedBy: owner, restore: true) }
        .task(id: draft?.activeRows) {
            // Only a running preview follows edits; with Preview off the
            // draft stays on screen and nothing is sent.
            guard previewOn else { return }
            do { try await Task.sleep(nanoseconds: 140_000_000) } catch { return }
            guard !Task.isCancelled, previewOn else { return }
            // Lights already agreed to follow the edit. A new one asks first.
            sendPreview()
            askToWidenPreview()
        }
        .onReceive(NotificationCenter.default.publisher(for: .lumenCommand)) { note in
            switch LumenCommandBus.command(from: note) {
            case .saveLook?: save(.look)
            case .duplicateLook?: save(.copy)
            default: break
            }
        }
        // Swiping the sheet away would drop the draft without asking.
        .interactiveDismissDisabled(draft?.hasChanges == true)
        .confirmationDialog("Preview beyond your selection?", isPresented: $reviewingPreview,
                            titleVisibility: .visible) {
            Button(previewCandidates.count == 1 ? "Preview on 1 light" : "Preview on \(previewCandidates.count) lights") {
                guard draft?.activeIDs == previewCandidates else { return }
                previewConsent.approve(previewCandidates)
                sendPreview()
            }
            Button("Cancel", role: .cancel) { previewConsent.decline() }
        } message: {
            Text("This draft includes lights outside the original selection. Preview will use \(previewNames).")
        }
        .confirmationDialog("Discard your changes to this Look?", isPresented: $confirmingDiscard, titleVisibility: .visible) {
            Button("Discard changes", role: .destructive) { dismiss() }
            Button("Keep editing", role: .cancel) {}
        } message: {
            Text(previewOn ? "Lights in the preview go back to how they were." : "Your lights haven\u{2019}t been changed.")
        }
        .sheet(isPresented: $showingPalettes) {
            ComposerPaletteBrowser(selectedID: draft?.paletteID) { palette in draft?.pick(palette) }
        }
        .fileExporter(isPresented: Binding(get: { exported != nil }, set: { if !$0 { exported = nil } }),
                      document: exported, contentType: .json,
                      defaultFilename: "\(draft?.trimmedName ?? "Look") backup") { result in
            if case .failure(let error) = result {
                failure = (failure?.saving ?? .look, "The copy couldn\u{2019}t be saved either: \(error.localizedDescription)")
            }
        }
        .managedActionConfirmations(manager)
    }

    // MARK: Layout

    /// The table needs about 600 points beside a 300-point stage. Below that,
    /// and at accessibility text sizes, each light is a card.
    @ViewBuilder
    private func layout(_ draft: LookComposition, width: CGFloat) -> some View {
        let isWide = width >= 920 && !typeSize.isAccessibilitySize
        header(draft, isWide: isWide)
        notices(draft)
        if isWide {
            HStack(spacing: 0) {
                ScrollView { lightList(draft, asTable: true).padding(PolarSpacing.md) }
                Rectangle().fill(Polar.ruleSoft).frame(width: 1)
                VStack(alignment: .leading, spacing: 12) {
                    previewControls(draft)
                        .polarPanel(fill: Polar.desk, padding: 14)
                    stage(draft).frame(maxHeight: .infinity)
                }
                .padding(PolarSpacing.md)
                .frame(width: 300)
                .background(Polar.deck)
            }
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: PolarSpacing.sm) {
                    stageDisclosure(draft)
                    lightList(draft, asTable: width >= 640 && !typeSize.isAccessibilitySize)
                }
                .padding(PolarSpacing.md)
            }
            .scrollDismissesKeyboard(.interactively)
            // On a small phone the keyboard leaves room for one of them.
            .safeAreaInset(edge: .bottom, spacing: 0) { if !editingName { previewBar(draft) } }
        }
    }

    private func previewBar(_ draft: LookComposition) -> some View {
        previewControls(draft)
            .padding(.horizontal, PolarSpacing.md)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Polar.desk)
            .overlay(alignment: .top) { Rectangle().fill(Polar.rule).frame(height: 1) }
            .polarPinnedBar()
    }

    // MARK: Header

    private func header(_ draft: LookComposition, isWide: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if isWide {
                HStack(spacing: PolarSpacing.sm) {
                    closeButton
                    nameField.frame(maxWidth: 280)
                    Text(summary(draft)).font(.polarUI(12)).foregroundStyle(Polar.meter).lineLimit(1)
                    Spacer(minLength: 8)
                    if editing != nil { duplicateButton(draft) }
                    Button("Revert") { self.draft?.revert() }
                        .buttonStyle(PolarButtonStyle(kind: .quiet))
                        .disabled(!draft.hasChanges)
                    saveButton(draft)
                }
            } else {
                HStack(spacing: 8) {
                    closeButton
                    Spacer(minLength: 8)
                    Menu {
                        Button("Revert") { self.draft?.revert() }.disabled(!draft.hasChanges)
                        Button("Save as a copy") { save(.copy) }.disabled(!draft.canSave)
                    } label: {
                        Image(systemName: "ellipsis.circle").font(.polarUI(18)).lumenInteractiveTarget()
                    }
                    .menuIndicator(.hidden)
                    // A Mac menu button otherwise takes the whole row.
                    .fixedSize()
                    .accessibilityLabel("More")
                    saveButton(draft)
                }
                nameField
                Text(summary(draft))
                    .font(.polarUI(12))
                    .foregroundStyle(Polar.meter)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, PolarSpacing.md)
        .padding(.vertical, 10)
        .background(Polar.desk)
        .overlay(alignment: .bottom) { Rectangle().fill(Polar.ruleSoft).frame(height: 1) }
        .polarPinnedBar()
    }

    private var closeButton: some View {
        Button("Close", action: close)
            .buttonStyle(PolarButtonStyle(kind: .quiet))
            .keyboardShortcut(.cancelAction)
            .accessibilityHint(previewOn ? "Puts the previewed lights back" : "Doesn\u{2019}t change any light")
            .accessibilityIdentifier("composer-close")
    }

    private var nameField: some View {
        TextField("Look name", text: Binding(get: { draft?.name ?? "" }, set: { draft?.name = $0 }))
            .textFieldStyle(.plain)
            .font(.polarDisplay(18, weight: .bold))
            .focused($editingName)
            .submitLabel(.done)
            .frame(minHeight: PolarTouch.minimum)
            .accessibilityLabel("Look name")
            .accessibilityIdentifier("composer-name")
    }

    private func duplicateButton(_ draft: LookComposition) -> some View {
        Button("Duplicate") { save(.copy) }
            .buttonStyle(PolarButtonStyle(kind: .quiet, compact: true))
            .desktopHelp("Save this draft as a new Look (\u{2318}D)")
            .disabled(!draft.canSave)
    }

    private func saveButton(_ draft: LookComposition) -> some View {
        Button("Save") { save(.look) }
            .buttonStyle(PolarButtonStyle(kind: .prominent))
            .disabled(!draft.canSave)
            .accessibilityLabel("Save Look")
            .accessibilityHint(draft.canSave ? "" : "Give the Look a name and include at least one light first")
            .accessibilityIdentifier("composer-save")
    }

    /// "Bedroom · 3 of 4 lights · Unsaved".
    private func summary(_ draft: LookComposition) -> String {
        let place = draft.scope == .thisRoom ? currentRoom.name : "All rooms"
        let count = "\(draft.activeRows.count) of \(draft.listedRows.count) lights"
        let isUnsaved = editing == nil || draft.hasChanges || failure != nil
        return [place, count, isUnsaved ? "Unsaved" : nil].compactMap { $0 }.joined(separator: " \u{00B7} ")
    }

    // MARK: Notices

    @ViewBuilder
    private func notices(_ draft: LookComposition) -> some View {
        if let failure {
            VStack(alignment: .leading, spacing: 8) {
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Unsaved").font(.polarUI(13, weight: .semibold))
                        Text("\(failure.message) Your draft is still here, and nothing saved before has changed.")
                            .font(.polarUI(12))
                            .foregroundStyle(Polar.meter)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Polar.attention)
                }
                .accessibilityElement(children: .combine)
                PolarToolRow(spacing: 8) {
                    Button("Try again") { save(failure.saving) }
                        .buttonStyle(PolarButtonStyle(kind: .prominent, compact: true))
                    Button("Export a copy") { exportCopy(draft) }
                        .buttonStyle(PolarButtonStyle(kind: .quiet, compact: true))
                        .accessibilityHint("Saves a backup file holding this Look")
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Polar.attentionFill)
            .accessibilityIdentifier("composer-save-failed")
        } else if let savedCopyName {
            Label("Saved a copy as \u{201C}\(savedCopyName)\u{201D}. You\u{2019}re still editing the original draft.",
                  systemImage: "checkmark.circle.fill")
                .font(.polarUI(12, weight: .semibold))
                .foregroundStyle(Polar.mint)
                .fixedSize(horizontal: false, vertical: true)
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: Lights

    private func lightList(_ draft: LookComposition, asTable: Bool) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            paletteStrip(draft)
            VStack(alignment: .leading, spacing: 6) {
                Picker("Lights in this Look", selection: Binding(get: { draft.scope }, set: { self.draft?.scope = $0 })) {
                    Text("This room").tag(LookOutputScope.thisRoom)
                    Text("All rooms").tag(LookOutputScope.allRooms)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(maxWidth: 320)
                Text(scopeNote(draft))
                    .font(.polarUI(12))
                    .foregroundStyle(Polar.meter)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("composer-scope-note")
            }
            if asTable { columnHeader }
            ForEach(draft.listedRows) { row in
                if let device = light(row.id) {
                    LookComposerRow(row: rowBinding(row), device: device, roomName: roomOf(row.id)?.name ?? "No room",
                                    asTable: asTable)
                }
            }
            if draft.listedRows.isEmpty {
                Text("None of this room\u{2019}s lights have been found yet. Add or find lights first, then compose a Look.")
                    .font(.polarUI(13))
                    .foregroundStyle(Polar.meter)
                    .padding(.vertical, PolarSpacing.lg)
            }
        }
    }

    private func rowBinding(_ row: LookDraftRow) -> Binding<LookDraftRow> {
        Binding(
            get: { draft?.rows.first { $0.id == row.id } ?? row },
            set: { value in
                guard let index = draft?.rows.firstIndex(where: { $0.id == row.id }) else { return }
                draft?.rows[index] = value
            }
        )
    }

    /// Who is in, and what happens to any light that is not on the list.
    private func scopeNote(_ draft: LookComposition) -> String {
        var parts = [draft.scope == .thisRoom
            ? "Only lights in \(currentRoom.name) can change."
            : "Lights in other rooms change only if you include them."]
        if !draft.leftOut.isEmpty {
            parts.append("\(draft.leftOut.count) included light\(draft.leftOut.count == 1 ? "" : "s") in other rooms \(draft.leftOut.count == 1 ? "is" : "are") left out.")
        }
        if draft.keptCount > 0 {
            let one = draft.keptCount == 1
            parts.append("\(draft.keptCount) other light\(one ? "" : "s") saved in this Look \(one ? "isn\u{2019}t" : "aren\u{2019}t") listed and stay\(one ? "s" : "") as saved.")
        }
        let layouts = draft.activeRows.filter(\.keepsLayout).count
        if layouts > 0 {
            parts.append("Palettes skip the \(layouts) light\(layouts == 1 ? "" : "s") keeping a layout.")
        }
        return parts.joined(separator: " ")
    }

    private func paletteStrip(_ draft: LookComposition) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                PolarSectionLabel("Start from a palette")
                Spacer(minLength: 8)
                Button("All \(ComposerPalette.choices.count)") { showingPalettes = true }
                    .buttonStyle(PolarButtonStyle(kind: .quiet, compact: true))
                    .accessibilityLabel("All \(ComposerPalette.choices.count) palettes")
                    .accessibilityIdentifier("composer-all-palettes")
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    // A pick from the full list stays visible here.
                    if let picked = ComposerPalette.choices.first(where: { $0.id == draft.paletteID }),
                       !ComposerPalette.quickPicks.contains(where: { $0.id == picked.id }) {
                        paletteButton(picked, isSelected: true)
                    }
                    ForEach(ComposerPalette.quickPicks) { palette in
                        paletteButton(palette, isSelected: draft.paletteID == palette.id)
                    }
                }
            }
        }
    }

    private func paletteButton(_ palette: ComposerPalette, isSelected: Bool) -> some View {
        Button { draft?.pick(palette) } label: {
            HStack(spacing: 8) {
                ZStack {
                    LookArtwork(colors: palette.theme.colors.prefix(4).map(\.color),
                                symbol: RoomLookTemplate.everyday.first { $0.themeID == palette.theme.id }?.symbol)
                    if isSelected {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(Polar.stage, Polar.chalk)
                            .accessibilityHidden(true)
                    }
                }
                .frame(width: 44, height: 36)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                VStack(alignment: .leading, spacing: 3) {
                    Text(palette.name).font(.polarUI(13, weight: .semibold))
                    PaletteDots(palette: palette)
                }
                .padding(.trailing, 7)
            }
            .padding(5)
            .background(Polar.raised, in: RoundedRectangle(cornerRadius: 11))
            .overlay(RoundedRectangle(cornerRadius: 11)
                .strokeBorder(isSelected ? Polar.select : Polar.rule, lineWidth: isSelected ? 2 : 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .help("Recolor the included lights with \(palette.name)")
    }

    private var columnHeader: some View {
        HStack(spacing: 12) {
            Color.clear.frame(width: max(18, PolarTouch.minimum), height: 1)
            Text("LIGHT").frame(maxWidth: .infinity, alignment: .leading)
            Text("POWER").frame(width: 64, alignment: .leading)
            Text("COLOR").frame(width: 132, alignment: .leading)
            Text("LEVEL").frame(width: 180, alignment: .leading)
        }
        .font(.polarMono(11, weight: .semibold))
        .tracking(0.8)
        .foregroundStyle(Polar.meter)
        .padding(.horizontal, 14)
        .accessibilityHidden(true)
    }

    // MARK: Picture

    private func stage(_ draft: LookComposition) -> some View {
        ComposerStage(rows: draft.activeRows, lit: previewOn, anchor: { id in
            roomOf(id)?.anchor(for: id) ?? PlanAnchor(x: 0.5, y: 0.5)
        }, silhouette: { id in
            light(id).map { LightPageModel.resolve($0).silhouette } ?? .bulb
        })
    }

    /// The picture is a help, not a control, so on a narrow screen it stays
    /// folded until asked for and the lights come first.
    private func stageDisclosure(_ draft: LookComposition) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Button { showingStage.toggle() } label: {
                HStack(spacing: 6) {
                    Text(showingStage ? "Hide picture" : "Show picture").font(.polarUI(13, weight: .semibold))
                    Image(systemName: showingStage ? "chevron.up" : "chevron.down").font(.polarUI(11, weight: .semibold))
                }
                .foregroundStyle(Polar.select)
                .frame(minHeight: PolarTouch.minimum)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(showingStage ? "Hide the picture of this Look" : "Show a picture of this Look")
            if showingStage { stage(draft).frame(height: 220) }
        }
    }

    // MARK: Preview

    private func previewControls(_ draft: LookComposition) -> some View {
        let eligibility = manager.previewEligibility(for: draft.activeIDs)
        let status = previewStatus(draft, eligibility)
        return VStack(alignment: .leading, spacing: 4) {
            Toggle(isOn: previewBinding) {
                Text("Preview on lights").font(.polarUI(14, weight: .semibold))
            }
            .toggleStyle(.switch)
            .tint(Polar.accentFill)
            .frame(minHeight: PolarTouch.minimum)
            .disabled(!eligibility.canPreview && !previewOn)
            .accessibilityHint(eligibility.reason ?? "Shows this draft on \(eligibility.eligible) of \(eligibility.requested) lights")
            .accessibilityIdentifier("composer-preview")
            Text(status)
                .font(.polarUI(12))
                .foregroundStyle(previewOn ? Polar.mint : Polar.meter)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("composer-preview-status")
                .onChange(of: status) { ScreenReader.announce($0) }
        }
    }

    private func previewStatus(_ draft: LookComposition, _ eligibility: LookPreviewEligibility) -> String {
        if previewOn, let report = manager.previewReport() {
            let held = previewConsent.heldBack(from: draft.activeIDs).count
            let note = held == 0 ? ""
                : " \(held) more in this Look \(held == 1 ? "is" : "are") outside your selection and not in the preview. Turn Preview off and on to add \(held == 1 ? "it" : "them")."
            return "\(report.summary). Close puts them back; Save keeps them.\(note)"
        }
        if let reason = eligibility.reason { return "Preview off. \(reason)" }
        guard eligibility.eligible < eligibility.requested else {
            return "Preview off. Your lights are untouched, and saving won\u{2019}t change them."
        }
        return "Preview off. \(eligibility.eligible) of \(eligibility.requested) lights can show it; the rest aren\u{2019}t answering."
    }

    private var previewNames: String {
        tableLights.filter { previewCandidates.contains($0.id) }.map {
            let room = roomOf($0.id)?.name ?? "No room"
            return "\($0.label) (\(room))"
        }.joined(separator: ", ")
    }

    private var previewBinding: Binding<Bool> {
        Binding(get: { previewOn }, set: { on in
            guard on else {
                manager.endPreview(ownedBy: owner, restore: true)
                return
            }
            previewConsent = PreviewConsent(
                opening: target.deviceIDs(in: manager.devices(in: currentRoom).map(\.id)))
            if !askToWidenPreview() { sendPreview() }
        })
    }

    /// Names every light in the draft before the preview reaches one nobody
    /// has agreed to. False when there is nothing to ask.
    @discardableResult
    private func askToWidenPreview() -> Bool {
        guard let draft, previewConsent.mustAsk(about: draft.activeIDs) else { return false }
        previewCandidates = draft.activeIDs
        reviewingPreview = true
        return true
    }

    /// Only ever to lights the person has agreed to, whoever calls this.
    private func sendPreview() {
        guard let draft else { return }
        let snapshots = draft.previewSnapshots(kelvins: kelvins).filter { previewConsent.allowed.contains($0.key) }
        manager.previewComposedLook(snapshots,
                                    updating: previewOn ? manager.rehearsalSceneID : nil,
                                    owner: owner, name: draft.trimmedName.isEmpty ? "Look" : draft.trimmedName)
    }

    // MARK: Actions

    private func load() {
        guard draft == nil else { return }
        let roomLights = Set(currentRoom.lightIDs)
        if let editing {
            draft = LookComposition(editing: editing, lights: tableLights, roomLightIDs: roomLights)
        } else {
            let found = manager.devices(in: currentRoom).map(\.id)
            draft = LookComposition(palette: ComposerPalette.choices.first, lights: tableLights,
                                    roomLightIDs: roomLights, included: target.deviceIDs(in: found))
        }
    }

    private func close() {
        if draft?.hasChanges == true || failure != nil { confirmingDiscard = true } else { dismiss() }
    }

    private func save(_ saving: Saving) {
        guard let draft, draft.canSave else { return }
        // Catch the preview up first, so the lights kept on show what was saved.
        if saving == .look, previewOn { sendPreview() }
        let snapshots = draft.savedSnapshots(kelvins: kelvins)
        savedCopyName = nil
        do {
            switch saving {
            case .look:
                try manager.commitComposedLook(name: draft.name, snapshots: snapshots,
                                               replacing: editing?.id, id: composerID)
                failure = nil
                // A running preview already shows the saved Look, so it stays
                // on the lights; with Preview off nothing moved.
                manager.endPreview(ownedBy: owner, restore: false)
                dismiss()
            case .copy:
                let name = LookDraftBuilder.copyName(for: draft.trimmedName, existing: manager.scenes.map(\.name))
                try manager.commitComposedLook(name: name, snapshots: snapshots, id: copyID)
                failure = nil
                copyID = UUID()
                savedCopyName = name
                ScreenReader.announce("Saved a copy as \(name)")
            }
        } catch {
            failure = (saving, error.localizedDescription)
            ScreenReader.announce("Not saved. \(error.localizedDescription)")
        }
    }

    private func exportCopy(_ draft: LookComposition) {
        let look = LightingScene(id: editing?.id ?? composerID, name: draft.trimmedName,
                                 snapshots: draft.savedSnapshots(kelvins: kelvins))
        do {
            exported = RoomLookBackupDocument(data: try manager.exportData(including: look))
        } catch {
            failure = (failure?.saving ?? .look, "The copy couldn\u{2019}t be made: \(error.localizedDescription)")
        }
    }
}

private struct PaletteDots: View {
    let palette: ComposerPalette

    var body: some View {
        HStack(spacing: -4) {
            ForEach(Array(palette.theme.colors.prefix(4).enumerated()), id: \.offset) { _, color in
                Circle().fill(color.color)
                    .overlay(Circle().stroke(Polar.desk, lineWidth: 1.5))
                    .frame(width: 12, height: 12)
            }
        }
        .accessibilityHidden(true)
    }
}

/// Every palette in the catalogue, by mood. Picking one recolours the draft;
/// it sends nothing unless Preview is already on.
struct ComposerPaletteBrowser: View {
    @Environment(\.dismiss) private var dismiss
    let selectedID: String?
    let pick: (ComposerPalette) -> Void
    @State private var query: String = ""

    static func matches(_ query: String) -> [(category: LightingTheme.Category, palettes: [ComposerPalette])] {
        let words = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return LightingTheme.Category.allCases.compactMap { category in
            let palettes = ComposerPalette.choices.filter { palette in
                palette.theme.category == category && (words.isEmpty
                    || palette.name.localizedCaseInsensitiveContains(words)
                    || palette.theme.summary.localizedCaseInsensitiveContains(words)
                    || category.rawValue.localizedCaseInsensitiveContains(words))
            }
            return palettes.isEmpty ? nil : (category, palettes)
        }
    }

    var body: some View {
        let groups = Self.matches(query)
        VStack(spacing: 0) {
            PolarSheetHeader(title: "All palettes", detail: "Recolors the lights included in this Look.",
                             doneTitle: "Close") { dismiss() }
            TextField("Find a palette", text: $query)
                .textFieldStyle(.roundedBorder)
                .frame(minHeight: PolarTouch.minimum)
                .padding(.horizontal, PolarSpacing.md)
                .padding(.vertical, 8)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 6) {
                    ForEach(groups, id: \.category) { group in
                        PolarSectionLabel(group.category.rawValue).padding(.top, 10)
                        ForEach(group.palettes) { palette in row(palette) }
                    }
                    if groups.isEmpty {
                        Text("No palette matches \u{201C}\(query)\u{201D}.").font(.polarUI(13)).foregroundStyle(Polar.meter)
                    }
                }
                .padding(PolarSpacing.md)
            }
        }
        .background(Polar.stage)
        .foregroundStyle(Polar.chalk)
        .sheetFrame(minWidth: 440, idealWidth: 520, minHeight: 460, idealHeight: 620)
    }

    private func row(_ palette: ComposerPalette) -> some View {
        Button {
            pick(palette)
            dismiss()
        } label: {
            HStack(spacing: 12) {
                PaletteDots(palette: palette)
                VStack(alignment: .leading, spacing: 2) {
                    Text(palette.name).font(.polarUI(14, weight: .semibold))
                    Text(palette.theme.summary)
                        .font(.polarUI(12))
                        .foregroundStyle(Polar.meter)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                if palette.id == selectedID {
                    Image(systemName: "checkmark").foregroundStyle(Polar.mint).accessibilityHidden(true)
                }
            }
            .multilineTextAlignment(.leading)
            .padding(10)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .background(Polar.desk, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(palette.id == selectedID ? .isSelected : [])
        .accessibilityIdentifier("palette-\(palette.id)")
    }
}

/// One light in the draft: in or out, on or off, colour and level. A row of a
/// table where there is room for one, a card where there is not.
private struct LookComposerRow: View {
    @Binding var row: LookDraftRow
    @ObservedObject var device: LightDevice
    let roomName: String
    let asTable: Bool
    @State private var confirmingFlatten: Bool = false

    private var modelLine: String {
        let line = LightPageModel.resolve(device).modelLine
        if !line.isEmpty { return line }
        return [device.brand.displayName, device.sku].compactMap { $0 }.joined(separator: " ")
    }
    private var level: String { "\(Int((row.level * 100).rounded()))%" }

    var body: some View {
        Group {
            if asTable { table } else { card }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Polar.desk))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .stroke(row.included ? Polar.rule : Polar.ruleSoft, lineWidth: 1))
        .confirmationDialog("Replace the layout on \(device.label)?", isPresented: $confirmingFlatten, titleVisibility: .visible) {
            Button("Use one color", role: .destructive) { row.replacesLayout = true }
            Button("Keep the layout", role: .cancel) {}
        } message: {
            Text("This Look holds a layout for this light. One color replaces it when you save.")
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(device.label)
        .accessibilityIdentifier("composer-row-\(device.label)")
    }

    private var table: some View {
        HStack(spacing: 12) {
            include
            identity.frame(maxWidth: .infinity, alignment: .leading)
            power.labelsHidden().frame(width: 64, alignment: .leading).disabled(!row.included)
            colour.frame(width: 132, alignment: .leading).disabled(!row.included)
            levelSlider.frame(width: 180).disabled(!row.included)
        }
        .opacity(row.included ? 1 : 0.6)
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 8) {
            // The whole line includes the light, not only the box.
            Button { row.included.toggle() } label: {
                HStack(spacing: 12) {
                    PolarCheckmark(isOn: row.included)
                    identity
                    Spacer(minLength: 0)
                }
                .frame(minHeight: PolarTouch.minimum)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Include \(device.label)")
            .accessibilityValue(row.included ? "Included" : "Not included")
            .accessibilityAddTraits(row.included ? .isSelected : [])
            .accessibilityIdentifier("composer-include-\(device.label)")
            if row.included {
                power
                colour
                levelSlider
            }
        }
    }

    private var include: some View {
        PolarCheckbox(isOn: $row.included, label: "Include \(device.label)")
            .accessibilityIdentifier("composer-include-\(device.label)")
    }

    private var identity: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(device.label)
                .font(.polarUI(14, weight: .semibold))
                .fixedSize(horizontal: false, vertical: true)
            Text([roomName, modelLine, device.isStale ? "not answering" : nil].compactMap { $0 }.joined(separator: " \u{00B7} "))
                .font(.polarUI(12))
                .foregroundStyle(Polar.meter)
                .fixedSize(horizontal: false, vertical: true)
        }
        .multilineTextAlignment(.leading)
    }

    private var power: some View {
        Toggle(isOn: $row.isOn) {
            Text(row.isOn ? "On" : "Off").font(.polarUI(13))
        }
        .toggleStyle(.switch)
        .tint(Polar.accentFill)
        .frame(minHeight: PolarTouch.minimum)
        .accessibilityLabel("\(device.label) power in this Look")
        .accessibilityValue(row.isOn ? "On" : "Off")
    }

    @ViewBuilder
    private var colour: some View {
        if row.keepsLayout {
            HStack(spacing: 8) {
                Text("Keeps its layout").font(.polarUI(12)).foregroundStyle(Polar.meter)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Change\u{2026}") { confirmingFlatten = true }
                    .buttonStyle(PolarButtonStyle(kind: .quiet, compact: true))
                    .accessibilityLabel("Replace the layout on \(device.label) with one color")
            }
        } else {
            HStack(spacing: 10) {
                ColorPicker("\(device.label) color", selection: colorBinding, supportsOpacity: false)
                    .polarColorWell(row.color, width: max(30, PolarTouch.minimum), height: max(22, PolarTouch.minimum))
                    .accessibilityLabel("\(device.label) color")
                Text(row.hex).font(.polarMono(12)).foregroundStyle(Polar.meter)
                if row.hasLayout {
                    Button("Keep layout") { row.replacesLayout = false }
                        .buttonStyle(PolarButtonStyle(kind: .quiet, compact: true))
                }
            }
        }
    }

    private var levelSlider: some View {
        HStack(spacing: 8) {
            Slider(value: $row.level, in: LookDraftBuilder.minimumLevel...1)
                .tint(Polar.accent)
                .frame(minHeight: PolarTouch.minimum)
                .accessibilityLabel("\(device.label) level")
                .accessibilityValue(row.isOn ? level : "\(level) when it is turned on")
            Text(level)
                .font(.polarMono(12, weight: .semibold))
                .frame(minWidth: 40, alignment: .trailing)
                .accessibilityHidden(true)
        }
    }

    private var colorBinding: Binding<Color> {
        Binding(
            get: { row.color },
            set: { color in
                let c = color.rgbComponents
                row.rgb = LookDraftBuilder.rgb(red: c.r, green: c.g, blue: c.b)
            }
        )
    }
}

/// The composer's stage: included fixtures as glowing orbs at their room
/// positions in the draft's colours. Dimmed while Preview is off.
private struct ComposerStage: View {
    let rows: [LookDraftRow]
    let lit: Bool
    let anchor: (String) -> PlanAnchor
    let silhouette: (String) -> OrbSilhouette

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                RoundedRectangle(cornerRadius: Polar.radiusCard, style: .continuous)
                    .fill(Polar.stage)
                RoomBlueprint(guide: .outline, mirrored: false)
                    .padding(5)
                PolarStageGrid(spacing: 28)
                    .stroke(Polar.wall.opacity(0.55), lineWidth: 0.5)
                    .clipShape(RoundedRectangle(cornerRadius: Polar.radiusCard, style: .continuous))
                ForEach(rows) { row in
                    let point = anchor(row.id)
                    GlowingOrb(color: row.color, level: row.level, isOn: row.isOn,
                               silhouette: silhouette(row.id), size: 26, showsLevel: true)
                        .position(x: 24 + (geometry.size.width - 48) * point.x,
                                  y: 24 + (geometry.size.height - 48) * point.y)
                }
                .opacity(lit ? 1 : 0.8)
                .saturation(lit ? 1 : 0.9)
            }
            .overlay(RoundedRectangle(cornerRadius: Polar.radiusCard, style: .continuous)
                .stroke(Polar.ruleSoft, lineWidth: 1))
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Picture of this Look, \(rows.count) light\(rows.count == 1 ? "" : "s"), \(rows.filter(\.isOn).count) on")
    }
}

/// Square grid lines for stage backdrops.
struct PolarStageGrid: Shape {
    var spacing: CGFloat = 32

    func path(in rect: CGRect) -> Path {
        var path = Path()
        guard spacing > 2 else { return path }
        var x = rect.minX + spacing
        while x < rect.maxX {
            path.move(to: CGPoint(x: x, y: rect.minY))
            path.addLine(to: CGPoint(x: x, y: rect.maxY))
            x += spacing
        }
        var y = rect.minY + spacing
        while y < rect.maxY {
            path.move(to: CGPoint(x: rect.minX, y: y))
            path.addLine(to: CGPoint(x: rect.maxX, y: y))
            y += spacing
        }
        return path
    }
}

struct ComposerRoomPreview: View {
    @EnvironmentObject private var manager: LightManager
    let room: Room
    let lights: [LightDevice]
    let targetIDs: Set<String>
    let theme: LightingTheme
    let paletteAssignments: [String: Int]?
    let spatialField: SpatialFieldVector

    private var plans: [String: ThemeFixturePlan] {
        let fixtures = lights.filter { targetIDs.contains($0.id) }.map {
            ThemeFixture(
                id: $0.id,
                capability: manager.themeCapability(for: $0),
                kelvin: $0.kelvin,
                anchor: manager.planAnchor(for: $0.id, in: room)
            )
        }
        let plan: ThemePlan
        if let paletteAssignments {
            plan = ThemePlanner.planExact(
                theme,
                fixtures: fixtures,
                paletteIndices: paletteAssignments
            )
        } else {
            plan = ThemePlanner.plan(theme, fixtures: fixtures, spatialField: spatialField)
        }
        return Dictionary(uniqueKeysWithValues: plan.fixtures.map { ($0.fixtureID, $0) })
    }

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                RoundedRectangle(cornerRadius: 18).fill(Lumen.floor)
                spatialPreviewWash
                    .clipShape(RoundedRectangle(cornerRadius: 18))
                RoundedRectangle(cornerRadius: 18).stroke(Lumen.graphite, lineWidth: 3)

                if paletteAssignments == nil {
                    VStack {
                        HStack(spacing: 5) {
                            Image(systemName: spatialField.icon)
                                .font(.system(size: 10, weight: .semibold))
                            Text(spatialField.displayName.uppercased())
                                .font(LumenType.instrumentLabel(size: 9))
                                .tracking(0.9)
                            Spacer()
                        }
                        .foregroundStyle(Lumen.graphite.opacity(0.62))
                        Spacer()
                    }
                    .padding(12)
                    .allowsHitTesting(false)
                }

                ForEach(lights) { light in
                    let anchor = manager.planAnchor(for: light.id, in: room)
                    let plan = plans[light.id]
                    VStack(spacing: 4) {
                        ComposerFixtureSwatch(plan: plan)
                            .frame(width: 34, height: 34)
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .shadow(color: plan?.tone.displayColor.opacity(0.45) ?? .clear, radius: 14)
                        Text(light.label)
                            .font(LumenType.body(size: 10, weight: .semibold))
                            .lineLimit(1)
                    }
                    .opacity(targetIDs.contains(light.id) ? 1 : 0.32)
                    .position(
                        x: 45 + (geometry.size.width - 90) * anchor.x,
                        y: 35 + (geometry.size.height - 70) * anchor.y
                    )
                }
            }
        }
        .accessibilityLabel("Preview of \(theme.name) in \(room.name)")
    }

    @ViewBuilder
    private var spatialPreviewWash: some View {
        let colors = theme.colors.map { $0.color.opacity(0.24 * max(0.25, theme.brightness)) }
        if colors.isEmpty {
            EmptyView()
        } else if paletteAssignments != nil {
            LinearGradient(colors: colors, startPoint: .leading, endPoint: .trailing)
                .opacity(0.45)
        } else {
            switch spatialField {
            case .themeDefault, .westToEast:
                LinearGradient(colors: colors, startPoint: .leading, endPoint: .trailing)
            case .northToSouth:
                LinearGradient(colors: colors, startPoint: .top, endPoint: .bottom)
            case .diagonalSweep:
                LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)
            case .radialCenter:
                RadialGradient(colors: colors, center: .center, startRadius: 8, endRadius: 150)
            }
        }
    }
}

/// Planned segment, matrix, or panel colours for a fixture, scaled by the
/// look's overall brightness so the onscreen preview matches live output.
struct ComposerFixtureSwatch: View {
    let plan: ThemeFixturePlan?

    var body: some View {
        Group {
            if let plan {
                if let matrix = plan.matrix {
                    VStack(spacing: 1) {
                        ForEach(0..<matrix.height, id: \.self) { row in
                            HStack(spacing: 1) {
                                ForEach(0..<matrix.width, id: \.self) { column in
                                    let index = row * matrix.width + column
                                    let cell = matrix.containsZone(index) ? matrix.colors[index] : nil
                                    Rectangle().fill(
                                        cell.map { color in
                                            Color(
                                                hue: Double(color.hue) / 65_535,
                                                saturation: Double(color.saturation) / 65_535,
                                                brightness: max(0.04, Double(color.brightness) / 65_535 * plan.brightness)
                                            )
                                        } ?? .clear
                                    )
                                }
                            }
                        }
                    }
                } else if let segments = plan.segments {
                    HStack(spacing: 0) {
                        ForEach(sampledIndices(segments.colors.count), id: \.self) { index in
                            let segment = segments.colors[index]
                            let level = segment.isOn ? segment.brightness * plan.brightness : 0
                            Rectangle().fill(Color(red: segment.red * level, green: segment.green * level,
                                                   blue: segment.blue * level))
                        }
                    }
                } else if let panels = plan.panels {
                    HStack(spacing: 1) {
                        ForEach(sampledIndices(panels.count), id: \.self) { index in
                            Rectangle().fill(panels[index].emittedColor(scaledBy: plan.brightness))
                        }
                    }
                } else {
                    let rgb = plan.tone.rgb(atLevel: plan.brightness)
                    Rectangle().fill(Color(red: rgb.red, green: rgb.green, blue: rgb.blue))
                }
            } else {
                Rectangle().fill(Lumen.graphite.opacity(0.12))
            }
        }
        .accessibilityHidden(true)
    }

    private func sampledIndices(_ count: Int) -> [Int] {
        guard count > 1 else { return count == 1 ? [0] : [] }
        let samples = min(count, 24)
        return (0..<samples).map { $0 * (count - 1) / (samples - 1) }
    }
}
