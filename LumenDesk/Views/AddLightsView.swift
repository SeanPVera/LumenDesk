import SwiftUI

// MARK: - Add lights

/// The three steps of Add lights.
enum AddLightsStep: Int, CaseIterable, Identifiable {
    case discover
    case place
    case verify
    var id: Int { rawValue }

    var title: String {
        switch self {
        case .discover: return "Find lights"
        case .place: return "Place in a room"
        case .verify: return "Name and check"
        }
    }

    /// "Step 1 of 3 · Find lights"
    var caption: String { "Step \(rawValue + 1) of \(Self.allCases.count) \u{00B7} \(title)" }
}

enum RoomCommissioningProgress {
    static func canContinueFromFind(selectedCount: Int, discoveredCount: Int) -> Bool {
        discoveredCount == 0 || selectedCount > 0
    }

    /// Lights being set up that have not answered: not found any more, silent,
    /// or needing to be paired again.
    @MainActor
    static func unresolvedIDs(in lightIDs: [String], manager: LightManager) -> [String] {
        lightIDs.filter { id in
            guard let light = manager.device(withID: id) else { return true }
            return RoomCanvasStatus.resolve(light, manager: manager) == .needsAttention
        }
    }
}

/// Add lights: 1 find them and choose which to add (Nanoleaf controllers pair
/// from here), 2 pick the room and place them, 3 name them and check each one
/// answers. Everything chosen on the way is a draft. Rooms and names change
/// once, when Open room succeeds; leaving any other way changes nothing.
/// Pairing is the exception, and says so: it belongs to the controller.
struct AddOrRepairRoomView: View {
    @EnvironmentObject private var manager: LightManager
    @Environment(\.dismiss) private var dismiss
    @Binding var selectedRoomID: UUID?
    let onFinish: () -> Void
    /// Goes to a room, the same way tapping it in the sidebar does.
    var openRoom: ((UUID) -> Void)? = nil
    /// First run: say what is about to happen, and offer the Sample Room,
    /// before the first search and the permission prompt that comes with it.
    var asksBeforeSearching: Bool = false
    var initialStep: AddLightsStep = .discover

    @State private var step: AddLightsStep = .discover
    @State private var draft = RoomSetupDraft()
    @State private var newRoomName: String = ""
    @State private var pairingCandidate: NanoleafCandidate? = nil
    @State private var showingManualPairing: Bool = false
    @State private var manualPairingHost: String = ""
    @State private var pairedHere: Bool = false
    @State private var saveFailure: String? = nil
    @State private var confirmingDiscard: Bool = false
    /// The light picked out on the plan. Kept apart from the lights being
    /// added, so touching an orb never drops it from the list.
    @State private var placementSelection: Set<String> = []
    @State private var isArranging: Bool = AddOrRepairRoomView.arrangesFreely
    @State private var started = false
    @State private var rowOrder = FirstSeenOrder()

    #if os(iOS)
    private static let arrangesFreely = false
    #else
    private static let arrangesFreely = true
    #endif

    private var roomChoices: [Room] { draft.roomChoices(existing: manager.rooms) }
    private var stagedRoom: Room? { draft.stagedRoom(existing: manager.rooms) }
    private var stagedLights: [LightDevice] {
        (stagedRoom?.lightIDs ?? draft.lightIDs).compactMap { manager.device(withID: $0) }
    }
    private var unresolved: [String] {
        RoomCommissioningProgress.unresolvedIDs(in: stagedRoom?.lightIDs ?? [], manager: manager)
    }
    private var isIntroduction: Bool {
        step == .discover && !manager.isDemoMode && manager.discoveryOutcome == .notStarted
    }

    /// Nanoleaf controllers seen on the network that no light stands for yet.
    private var unpairedControllers: [NanoleafCandidate] {
        let known = Set(manager.devices.filter { $0.brand == .nanoleaf }.map(\.address))
        return manager.nanoleafCandidates.filter { !known.contains($0.endpoint.host) }
    }

    /// A row of step 1: a light, or a controller to pair first.
    private enum DiscoveryRow: Identifiable {
        case light(LightDevice)
        case controller(NanoleafCandidate)

        var id: String {
            switch self {
            case .light(let device): return device.id
            case .controller(let candidate): return "controller:\(candidate.id)"
            }
        }
    }

    private var discoveryRows: [DiscoveryRow] {
        rowOrder.arrange(manager.devices.map(DiscoveryRow.light) + unpairedControllers.map(DiscoveryRow.controller))
    }

    var body: some View {
        VStack(spacing: 0) {
            topBar
            ScrollView {
                VStack(alignment: .leading, spacing: PolarSpacing.md) {
                    if let saveFailure { failureCard(saveFailure) }
                    switch step {
                    case .discover: if isIntroduction { introduction } else { discoverStep }
                    case .place: placeStep
                    case .verify: verifyStep
                    }
                }
                .padding(PolarSpacing.md)
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }
            .scrollDismissesKeyboard(.interactively)
            .safeAreaInset(edge: .bottom, spacing: 0) { if !isIntroduction { footer } }
        }
        .background(Polar.stage)
        .foregroundStyle(Polar.chalk)
        .font(.polarUI(13))
        .sheetFrame(minWidth: 680, idealWidth: 820, minHeight: 520, idealHeight: 640)
        .interactiveDismissDisabled(draft.hasChanges(existing: manager.rooms))
        .confirmationDialog("Leave without saving?", isPresented: $confirmingDiscard, titleVisibility: .visible) {
            Button("Discard", role: .destructive) { dismiss() }
            Button("Keep going", role: .cancel) {}
        } message: {
            Text("Your rooms, lights and names stay as they were.\(pairedHere ? " The Nanoleaf controller you paired stays paired." : "")")
        }
        .sheet(item: $pairingCandidate) { candidate in
            NanoleafPairingView(candidate: candidate, destination: $draft.destinationID, roomChoices: roomChoices,
                                onPaired: didPair)
                .environmentObject(manager)
        }
        .sheet(isPresented: $showingManualPairing) {
            NanoleafPairingView(destination: $draft.destinationID, roomChoices: roomChoices, onPaired: didPair,
                                initialHost: manualPairingHost)
                .environmentObject(manager)
        }
        .onAppear {
            guard !started else { return }
            started = true
            step = initialStep
            draft.destinationID = selectedRoomID ?? manager.rooms.first?.id
            if step == .discover, !asksBeforeSearching, manager.canSearchUnasked, !manager.isScanning {
                manager.findLights()
            }
        }
        .onDisappear { manager.endSustainedIdentify() }
        .managedActionConfirmations(manager)
    }

    // MARK: Chrome

    private var topBar: some View {
        HStack(spacing: PolarSpacing.sm) {
            VStack(alignment: .leading, spacing: 6) {
                Text(isIntroduction ? "Add lights" : step.caption)
                    .font(.polarUI(13, weight: .semibold))
                    .foregroundStyle(Polar.meter)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                if !isIntroduction {
                    HStack(spacing: 4) {
                        ForEach(AddLightsStep.allCases) { item in
                            Capsule()
                                .fill(item.rawValue <= step.rawValue ? Polar.accent : Polar.raised)
                                .frame(width: 22, height: 4)
                        }
                    }
                    .accessibilityHidden(true)
                }
            }
            Spacer(minLength: 8)
            Button("Cancel", action: cancel)
                .buttonStyle(PolarButtonStyle(kind: .quiet))
                .keyboardShortcut(.cancelAction)
                .accessibilityHint("Your rooms stay as they are")
                .accessibilityIdentifier("setup-cancel")
        }
        .padding(.horizontal, PolarSpacing.md)
        .padding(.vertical, 10)
        .background(Polar.desk)
        .overlay(alignment: .bottom) { Rectangle().fill(Polar.ruleSoft).frame(height: 1) }
        .polarPinnedBar()
    }

    private var footer: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: PolarSpacing.sm) {
                backButton
                footerText.lineLimit(1)
                Spacer(minLength: 8)
                primaryButton
            }
            VStack(alignment: .leading, spacing: 8) {
                footerText.fixedSize(horizontal: false, vertical: true)
                HStack(spacing: PolarSpacing.sm) {
                    backButton
                    Spacer(minLength: 0)
                    primaryButton
                }
            }
        }
        .padding(.horizontal, PolarSpacing.md)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Polar.desk)
        .overlay(alignment: .top) { Rectangle().fill(Polar.ruleSoft).frame(height: 1) }
        .polarPinnedBar()
    }

    private var footerText: some View {
        Text(footerNote).font(.polarUI(12)).foregroundStyle(Polar.meter)
    }

    @ViewBuilder
    private var backButton: some View {
        if step != .discover {
            Button("Back") {
                manager.endSustainedIdentify()
                step = AddLightsStep(rawValue: step.rawValue - 1) ?? .discover
            }
            .buttonStyle(PolarButtonStyle(kind: .quiet))
        }
    }

    private var primaryButton: some View {
        Button(primaryButtonTitle) { advance() }
            .buttonStyle(PolarButtonStyle(kind: .prominent))
            .keyboardShortcut(.defaultAction)
            .disabled(!canAdvance)
            .accessibilityIdentifier("setup-continue")
    }

    private func failureCard(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Not saved yet").font(.polarUI(13, weight: .semibold))
                    Text("\(message) Everything you chose is still here, and your rooms haven\u{2019}t changed.")
                        .font(.polarUI(12))
                        .foregroundStyle(Polar.meter)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Polar.attention)
            }
            .accessibilityElement(children: .combine)
            Button("Try again", action: finish)
                .buttonStyle(PolarButtonStyle(kind: .prominent, compact: true))
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Polar.attentionFill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    // MARK: Before the first search

    private var introduction: some View {
        VStack(alignment: .leading, spacing: PolarSpacing.md) {
            RoomPlanMark(size: 52)
                .padding(12)
                .frame(maxWidth: .infinity)
                .background(
                    RadialGradient(colors: [Polar.violet.opacity(0.18), Polar.stage],
                                   center: .center, startRadius: 0, endRadius: 150),
                    in: RoundedRectangle(cornerRadius: Polar.radiusCard)
                )
                .accessibilityHidden(true)
            Text("Find lights on your network")
                .font(.polarDisplay(26, weight: .bold))
                .fixedSize(horizontal: false, vertical: true)
            Text("LumenDesk needs local network access to find and control LIFX, Govee, and Nanoleaf lights. Choose Find lights to start the search.")
                .font(.polarUI(14))
                .foregroundStyle(Polar.meter)
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 10) {
                Button { manager.findLights() } label: {
                    Text("Find lights").frame(maxWidth: .infinity)
                }
                .buttonStyle(PolarButtonStyle(kind: .prominent))
                .keyboardShortcut(.defaultAction)
                .accessibilityIdentifier("find-lights")
                Button { openSampleRoom() } label: {
                    Text("Try the Sample Room").frame(maxWidth: .infinity)
                }
                .buttonStyle(PolarButtonStyle(kind: .quiet))
                .accessibilityIdentifier("try-sample-room")
                Text("Explore simulated lights without searching your network or changing your lights.")
                    .font(.polarUI(12))
                    .foregroundStyle(Polar.meter)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: 420)
        }
        .frame(maxWidth: 520, alignment: .leading)
        .frame(maxWidth: .infinity)
        .padding(.top, PolarSpacing.lg)
    }

    // MARK: Step 1 · Find lights

    /// Nothing here moves while the search runs: people start tapping Add as
    /// soon as the first light shows.
    private var discoverStep: some View {
        let rows = discoveryRows
        return VStack(alignment: .leading, spacing: PolarSpacing.md) {
            DiscoveryOutcomeCard(tryAgain: { manager.findLights() },
                                 openSampleRoom: manager.devices.isEmpty ? openSampleRoom : nil,
                                 keepsItsHeight: !rows.isEmpty)
            if !rows.isEmpty {
                VStack(spacing: 0) {
                    ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                        if index > 0 { Rectangle().fill(Polar.ruleSoft).frame(height: 1) }
                        switch row {
                        case .light(let device): discoveryRow(device)
                        case .controller(let candidate): controllerRow(candidate)
                        }
                    }
                }
                .background(RoundedRectangle(cornerRadius: Polar.radiusCard, style: .continuous).fill(Polar.desk))
                .overlay(RoundedRectangle(cornerRadius: Polar.radiusCard, style: .continuous)
                    .stroke(Polar.ruleSoft, lineWidth: 1))
            }
            Button("Pair Nanoleaf by address\u{2026}") {
                manualPairingHost = ""
                showingManualPairing = true
            }
            .buttonStyle(PolarButtonStyle(kind: .quiet, compact: true))
            .disabled(manager.isDemoMode)
        }
        .onAppear { rowOrder.add(rows.map(\.id)) }
        .onChange(of: rows.map(\.id)) { rowOrder.add($0) }
    }

    private func modelLine(_ device: LightDevice) -> String {
        let line = LightPageModel.resolve(device).modelLine
        let model = line.isEmpty
            ? [device.brand.displayName, device.sku].compactMap { $0 }.joined(separator: " ")
            : line.components(separatedBy: " \u{00B7} ").prefix(2).joined(separator: " \u{00B7} ")
        if device.needsNanoleafPairing { return "\(model) \u{00B7} needs pairing" }
        let room = manager.room(forLightID: device.id)?.name
        return [model, room.map { "in \($0)" }, device.isStale ? "not answering" : nil]
            .compactMap { $0 }.joined(separator: " \u{00B7} ")
    }

    private func discoveryRow(_ device: LightDevice) -> some View {
        let selected = draft.lightIDs.contains(device.id)
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                lightIdentity(device)
                Spacer(minLength: 8)
                discoveryActions(device, selected: selected)
            }
            VStack(alignment: .leading, spacing: 8) {
                lightIdentity(device)
                discoveryActions(device, selected: selected)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func lightIdentity(_ device: LightDevice) -> some View {
        HStack(spacing: 12) {
            GlowingOrb(color: device.color, level: device.brightness, isOn: device.isOn,
                       silhouette: LightPageModel.resolve(device).silhouette, size: 26, stale: device.isStale)
            VStack(alignment: .leading, spacing: 2) {
                Text(device.label).font(.polarUI(14, weight: .semibold))
                Text(modelLine(device))
                    .font(.polarUI(12))
                    .foregroundStyle(device.isStale ? Polar.attention : Polar.meter)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    private func discoveryActions(_ device: LightDevice, selected: Bool) -> some View {
        PolarToolRow(spacing: 8) {
            Button("Identify") { manager.identify(device) }
                .buttonStyle(PolarButtonStyle(kind: .quiet, compact: true))
                .help("Flash this light, then put it back")
                .accessibilityLabel("Identify \(device.label)")
                .accessibilityHint("Flashes this light, then puts it back")
                .disabled(device.isStale)
            if device.needsNanoleafPairing {
                Button("Pair\u{2026}") { pair(device) }
                    .buttonStyle(PolarButtonStyle(kind: .prominent, compact: true))
                    .accessibilityLabel("Pair \(device.label)")
            } else {
                Button(selected ? "Added" : "Add") { draft.setIncluded(!selected, lightID: device.id) }
                    .buttonStyle(PolarButtonStyle(kind: selected ? .selected : .prominent, compact: true))
                    .accessibilityLabel("Add \(device.label)")
                    .accessibilityValue(selected ? "Added" : "Not added")
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .accessibilityIdentifier("add-\(device.label)")
            }
        }
    }

    private func controllerRow(_ candidate: NanoleafCandidate) -> some View {
        HStack(spacing: 12) {
            GlowingOrb(color: Polar.chalk, level: 0.5, isOn: false, silhouette: .panels, size: 26)
            VStack(alignment: .leading, spacing: 2) {
                Text(candidate.name).font(.polarUI(14, weight: .semibold))
                Text("Nanoleaf\(candidate.model.map { " \($0)" } ?? "") \u{00B7} needs pairing")
                    .font(.polarUI(12))
                    .foregroundStyle(Polar.meter)
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Button("Pair\u{2026}") { pairingCandidate = candidate }
                .buttonStyle(PolarButtonStyle(kind: .prominent, compact: true))
                .accessibilityLabel("Pair \(candidate.name)")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private func pair(_ device: LightDevice) {
        pairingCandidate = manager.nanoleafCandidates.first { $0.endpoint.host == device.address }
        if pairingCandidate == nil {
            manualPairingHost = device.address
            showingManualPairing = true
        }
    }

    /// A new light joins the ones being added. One paired again already has a
    /// room, and pairing is not a reason to move it.
    private func didPair(_ id: String) {
        pairedHere = true
        if manager.room(forLightID: id) == nil { draft.setIncluded(true, lightID: id) }
    }

    // MARK: Step 2 · Place

    private var placeStep: some View {
        VStack(alignment: .leading, spacing: PolarSpacing.md) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Which room are they in?")
                    .font(.polarDisplay(20, weight: .bold))
                    .accessibilityAddTraits(.isHeader)
                Text("Everything you\u{2019}re adding goes to one room. Placing lights is a memory aid, not a floor plan. Nothing moves until you finish.")
                    .font(.polarUI(12))
                    .foregroundStyle(Polar.meter)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !roomChoices.isEmpty {
                FlowChips(items: roomChoices.map { ($0.id, $0.name) }, selected: draft.destinationID) {
                    draft.destinationID = $0
                }
            }
            HStack(spacing: 8) {
                TextField("New room name", text: $newRoomName)
                    .textFieldStyle(.roundedBorder)
                    .submitLabel(.done)
                    .frame(maxWidth: 260, minHeight: PolarTouch.minimum)
                    .onSubmit(createRoom)
                    .accessibilityIdentifier("new-room-name")
                Button("Create") { createRoom() }
                    .buttonStyle(PolarButtonStyle(kind: .quiet, compact: true))
                    .disabled(newRoomName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityLabel("Create room")
            }
            if let note = movingNote {
                Label(note, systemImage: "arrow.right.square")
                    .font(.polarUI(12))
                    .foregroundStyle(Polar.pending)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let stagedRoom {
                if !Self.arrangesFreely, !stagedLights.isEmpty {
                    HStack {
                        Text(isArranging ? "Drag lights to where they are." : "Lights take a default place.")
                            .font(.polarUI(12))
                            .foregroundStyle(Polar.meter)
                        Spacer(minLength: 8)
                        Button(isArranging ? "Done arranging" : "Arrange") { isArranging.toggle() }
                            .buttonStyle(PolarButtonStyle(kind: isArranging ? .selected : .quiet, compact: true))
                    }
                }
                DirectionARoomField(
                    room: stagedRoom,
                    lights: stagedLights,
                    selection: $placementSelection,
                    allowsArranging: isArranging,
                    moveLight: { id, anchor in draft.place(id, at: anchor) }
                )
                .frame(height: 320)
            } else {
                Text("Choose or create the room these lights belong to.")
                    .font(.polarUI(13))
                    .foregroundStyle(Polar.meter)
                    .frame(maxWidth: .infinity, minHeight: 120)
                    .polarPanel()
            }
        }
    }

    /// Names lights that will leave another room, before they do.
    private var movingNote: String? {
        let moving = draft.lightIDs.compactMap { id -> String? in
            guard let from = manager.room(forLightID: id), from.id != draft.destinationID else { return nil }
            return "\(manager.device(withID: id)?.label ?? "A light") from \(from.name)"
        }
        guard !moving.isEmpty else { return nil }
        let shown = moving.prefix(3).joined(separator: ", ")
        return "Moves \(shown)\(moving.count > 3 ? " and \(moving.count - 3) more" : "") when you finish."
    }

    // MARK: Step 3 · Name and check

    private var verifyStep: some View {
        let waiting = unresolved
        return VStack(alignment: .leading, spacing: PolarSpacing.md) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Name them, and check they answer")
                    .font(.polarDisplay(20, weight: .bold))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                Text("Names are saved when you open the room. Identify flashes a light and puts it back.")
                    .font(.polarUI(12))
                    .foregroundStyle(Polar.meter)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !waiting.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Label("\(waiting.count) of \(stagedRoom?.lightIDs.count ?? 0) lights \(waiting.count == 1 ? "isn\u{2019}t" : "aren\u{2019}t") answering. You can open the room anyway: \(waiting.count == 1 ? "it stays" : "they stay") in it, marked Needs attention, until \(waiting.count == 1 ? "it answers" : "they answer").",
                          systemImage: RoomCanvasStatus.needsAttention.symbol)
                        .font(.polarUI(12))
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Search again") { manager.findLights() }
                        .buttonStyle(PolarButtonStyle(kind: .quiet, compact: true))
                        .disabled(manager.isScanning)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Polar.attention.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(Polar.attention.opacity(0.45), lineWidth: 1))
            }
            VStack(spacing: 8) {
                ForEach(stagedLights) { device in verifyRow(device) }
                ForEach(stagedRoom.map { manager.missingFixtures(in: $0) } ?? []) { fixture in
                    HStack(spacing: 12) {
                        Image(systemName: fixture.status.symbol).foregroundStyle(fixture.status.color)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(fixture.name).font(.polarUI(14, weight: .semibold))
                            Text(fixture.detail()).font(.polarUI(12)).foregroundStyle(Polar.meter)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(14)
                    .accessibilityElement(children: .combine)
                }
                if stagedRoom?.lightIDs.isEmpty != false {
                    Text("This room has no lights yet. You can add them whenever you like.")
                        .font(.polarUI(13))
                        .foregroundStyle(Polar.meter)
                }
            }
        }
    }

    private func verifyRow(_ device: LightDevice) -> some View {
        let status = RoomCanvasStatus.resolve(device, manager: manager)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                GlowingOrb(color: device.color, level: device.brightness, isOn: device.isOn,
                           silhouette: LightPageModel.resolve(device).silhouette, size: 24, stale: device.isStale)
                TextField("Light name", text: Binding(
                    get: { draft.names[device.id] ?? device.label },
                    set: { draft.rename(device.id, to: $0, current: device.label) }
                ))
                .textFieldStyle(.roundedBorder)
                .submitLabel(.done)
                .font(.polarUI(14, weight: .semibold))
                .frame(minHeight: PolarTouch.minimum)
                .accessibilityLabel("Name of \(device.label)")
                .accessibilityIdentifier("name-\(device.label)")
            }
            if let note = draft.nameNote(for: device.id, others: manager.devices.map { ($0.id, $0.label) }) {
                Text(note).font(.polarUI(12)).foregroundStyle(Polar.pending)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    RoomCanvasStatusBadge(status: status, compact: true)
                    Spacer(minLength: 8)
                    verifyAction(device)
                }
                VStack(alignment: .leading, spacing: 8) {
                    RoomCanvasStatusBadge(status: status, compact: true)
                    verifyAction(device)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Polar.desk))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Polar.ruleSoft, lineWidth: 1))
    }

    @ViewBuilder
    private func verifyAction(_ device: LightDevice) -> some View {
        if device.isStale {
            Button("Check connection") { manager.checkConnection(device) }
                .buttonStyle(PolarButtonStyle(kind: .quiet, compact: true))
                .accessibilityLabel("Check connection to \(device.label)")
        } else {
            Button("Identify") { manager.identify(device) }
                .buttonStyle(PolarButtonStyle(kind: .quiet, compact: true))
                .accessibilityLabel("Identify \(device.label)")
        }
    }

    // MARK: Flow

    private var canAdvance: Bool {
        switch step {
        case .discover:
            return RoomCommissioningProgress.canContinueFromFind(
                selectedCount: draft.lightIDs.count,
                discoveredCount: manager.devices.count
            )
        case .place: return stagedRoom != nil || !newRoomName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .verify: return stagedRoom != nil
        }
    }

    private var primaryButtonTitle: String {
        switch step {
        case .discover: return manager.devices.isEmpty ? "Continue without lights" : "Continue"
        case .place: return "Continue"
        case .verify: return "Open room"
        }
    }

    private var footerNote: String {
        switch step {
        case .discover:
            return manager.devices.isEmpty
                ? "Lights can be added later"
                : "\(draft.lightIDs.count) light\(draft.lightIDs.count == 1 ? "" : "s") to add"
        case .place:
            guard let stagedRoom else { return "Choose a room" }
            let count = draft.lightIDs.count
            return count == 0 ? stagedRoom.name : "\(count) light\(count == 1 ? "" : "s") to \(stagedRoom.name)"
        case .verify:
            let waiting = unresolved.count
            return waiting == 0 ? "Saves the room and its names" : "\(waiting) not answering yet"
        }
    }

    private func advance() {
        switch step {
        case .discover:
            manager.endSustainedIdentify()
            step = .place
        case .place:
            // A room typed but not created is still the room they mean.
            createRoom()
            guard stagedRoom != nil else { return }
            step = .verify
        case .verify:
            finish()
        }
    }

    /// The one place anything here is saved: the room, its lights, where they
    /// stand and every edited name, together or not at all.
    private func finish() {
        do {
            guard let id = try manager.commitRoomSetup(draft) else { return }
            saveFailure = nil
            if let openRoom { openRoom(id) } else { selectedRoomID = id }
            onFinish()
            dismiss()
        } catch {
            saveFailure = error.localizedDescription
            ScreenReader.announce("Not saved. \(error.localizedDescription)")
        }
    }

    private func cancel() {
        if draft.hasChanges(existing: manager.rooms) { confirmingDiscard = true } else { dismiss() }
    }

    private func createRoom() {
        if draft.addRoom(named: newRoomName) { newRoomName = "" }
    }

    private func openSampleRoom() {
        manager.endSustainedIdentify()
        manager.enterDemoMode()
        if let id = manager.rooms.first?.id {
            if let openRoom { openRoom(id) } else { selectedRoomID = id }
        }
        onFinish()
        dismiss()
    }
}

// MARK: - What the search found

/// How the last search went and the one thing to do next. Each cause has its
/// own wording, and only the ones settings can fix offer to open them.
struct DiscoveryOutcomeCard: View {
    @EnvironmentObject private var manager: LightManager
    let tryAgain: () -> Void
    /// Offered when there is nothing to choose from.
    var openSampleRoom: (() -> Void)? = nil
    /// With controls below it, the card is as tall while it searches as it will
    /// be afterwards. Search again arriving at the end of a search pushed those
    /// controls down as people tapped them.
    var keepsItsHeight: Bool = false

    private static let localNetworkPane = "x-apple.systempreferences:com.apple.preference.security?Privacy_LocalNetwork"
    private static let ordinaryStates: [DiscoveryOutcome] = [
        .searching(phase: "Probing the local network"), .found(responding: 1, known: 1)
    ]

    var body: some View {
        let outcome = manager.discoveryOutcome
        ZStack(alignment: .topLeading) {
            if keepsItsHeight {
                ForEach(Self.ordinaryStates.indices, id: \.self) { content(Self.ordinaryStates[$0]).hidden() }
            }
            content(outcome)
        }
        .polarPanel(fill: Polar.desk, radius: Polar.radiusCard, padding: 14)
        .onChange(of: outcome.title) { ScreenReader.announce($0) }
    }

    private func content(_ outcome: DiscoveryOutcome) -> some View {
        var isSearching = false
        if case .searching = outcome { isSearching = true }
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                if isSearching {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: symbol(outcome))
                        .foregroundStyle(outcome.isProblem ? Polar.pending : Polar.mint)
                        .accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(manager.isDemoMode && !isSearching ? "Sample Room lights" : outcome.title)
                        .font(.polarUI(15, weight: .semibold))
                    Text(manager.isDemoMode ? "These lights are simulated. Nothing here reaches a real one." : outcome.detail)
                        .font(.polarUI(12))
                        .foregroundStyle(Polar.meter)
                }
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("discovery-outcome")
            if !isSearching || keepsItsHeight {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { actions(outcome) }
                    VStack(alignment: .leading, spacing: 8) { actions(outcome) }
                }
                .disabled(isSearching)
            }
        }
    }

    @ViewBuilder
    private func actions(_ outcome: DiscoveryOutcome) -> some View {
        Button(outcome == .notStarted ? "Find lights" : "Search again", action: tryAgain)
            .buttonStyle(PolarButtonStyle(kind: outcome.isProblem || outcome == .notStarted ? .prominent : .quiet, compact: true))
            .accessibilityIdentifier("search-again")
        if outcome.suggestsSettings {
            Button("Open Settings") { PlatformOpener.openSettings(macPane: Self.localNetworkPane) }
                .buttonStyle(PolarButtonStyle(kind: .quiet, compact: true))
                .accessibilityHint("Local Network is listed under LumenDesk")
        }
        if let openSampleRoom {
            Button("Try the Sample Room", action: openSampleRoom)
                .buttonStyle(PolarButtonStyle(kind: .quiet, compact: true))
        }
    }

    private func symbol(_ outcome: DiscoveryOutcome) -> String {
        switch outcome {
        case .notStarted, .searching: return "magnifyingglass"
        case .found: return "checkmark.circle.fill"
        case .controllerNeedsPairing: return "hexagon.fill"
        case .permissionDenied: return "hand.raised.fill"
        case .noNetwork: return "wifi.slash"
        case .goveePortInUse, .socketsUnavailable, .blocked: return "exclamationmark.triangle.fill"
        case .nothingAnswered: return "questionmark.circle.fill"
        }
    }
}
