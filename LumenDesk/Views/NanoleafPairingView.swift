import SwiftUI

// MARK: - Pairing schedule

/// The timing of a Polar pairing attempt, kept pure so it can be tested.
///
/// 1. Hold: a 7-second countdown while the person holds the controller's
///    power button until its LED flashes. Nothing is sent. An Essentials bulb
///    has no button; its window is already open by now, and outlasts this.
/// 2. Listen: LumenDesk asks the controller for a token with the existing
///    pairing call (`LightManager.pairNanoleaf`, POST /api/v1/new). The
///    controller refuses (401/403, `.pairingWindowClosed`) until its pairing
///    window is open, so that one answer is retried every 3 seconds; any
///    other error fails at once.
/// 3. The whole attempt gives up 30 seconds after Start.
enum NanoleafPairingSchedule {
    static let holdSeconds = 7
    static let windowSeconds = 30
    static let retryInterval = 3

    static func shouldRetry(_ error: NanoleafError, elapsedSeconds: Int) -> Bool {
        error == .pairingWindowClosed && elapsedSeconds + retryInterval < windowSeconds
    }

    /// The address the countdown will pair with, checked before the user is
    /// asked to hold the button. Nil for a bad port or a host
    /// `NanoleafEndpoint` refuses (URL, credentials, loopback, non-LAN).
    static func endpoint(host: String, port: String) -> NanoleafEndpoint? {
        guard let portNumber = Int(port.trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
        return try? NanoleafEndpoint(host: host, port: portNumber)
    }

    /// "0:04"
    static func clock(_ seconds: Int) -> String {
        let s = max(0, seconds)
        return String(format: "%d:%02d", s / 60, s % 60)
    }
}

/// How to open a light's 30-second pairing window, in words.
///
/// A panel controller opens it from its power button. An Essentials bulb has
/// no button: Nanoleaf's Matter WiFi Essentials Open API says its window can
/// only be opened from the Nanoleaf app, with Connect to API in the device's
/// settings. Opening it comes before Start, because on a phone going to the
/// other app suspends this one. That document also doesn't promise the model
/// in what a bulb advertises, so a light of unknown model gets both.
struct NanoleafPairingGuide: Equatable {
    let title: String
    let steps: [String]
    /// Shown over the countdown, before anything is sent.
    let waiting: String
    /// What to do once the window closed without a token.
    let retry: String

    private static let noToken = "No token within \(NanoleafPairingSchedule.windowSeconds)s."
    private static let openBulbWindow = "In the Nanoleaf app, open the bulb\u{2019}s Device Settings, tap Connect to API, then Enable. Come straight back and press Start pairing, because the bulb accepts a new app for only 30 seconds."
    private static let missingBulbOption = "No Connect to API? Look for Enable API under Advanced Settings and turn it on, or update the bulb: it needs firmware 3.0.10 or later. Bulbs that use Thread instead of Wi\u{2011}Fi can\u{2019}t be paired here."

    init(family: NanoleafProductFamily?) {
        switch family {
        case .shapes, .lightPanels:
            title = "Hold the controller power button 5\u{2013}7 seconds"
            steps = ["Press Start pairing, then hold. The LED flashes when it enters pairing; keep holding until the countdown finishes."]
            waiting = "Hold the button\u{2026}"
            retry = "\(Self.noToken) Hold the button until the LED flashes and retry, or check Wi\u{2011}Fi."
        case .essentials:
            title = "Tap Connect to API in the Nanoleaf app"
            steps = ["An Essentials bulb has no button. \(Self.openBulbWindow)", Self.missingBulbOption]
            waiting = "Asking the bulb in a moment\u{2026}"
            retry = "\(Self.noToken) Tap Connect to API in the Nanoleaf app again, come straight back and retry, or check Wi\u{2011}Fi."
        case nil:
            title = "Let the light accept a new app"
            steps = ["Shapes or Aurora: press Start pairing, then hold the controller\u{2019}s power button 5\u{2013}7 seconds. The LED flashes when it enters pairing; keep holding until the countdown finishes.",
                     "Essentials bulb: it has no button. \(Self.openBulbWindow)",
                     Self.missingBulbOption]
            waiting = "Hold the button, or just wait for a bulb\u{2026}"
            retry = "\(Self.noToken) Hold the button until the LED flashes, or for a bulb tap Connect to API in the Nanoleaf app again. Then retry, or check Wi\u{2011}Fi."
        }
    }
}

enum NanoleafPairingPhase: Equatable {
    case ready
    case holding(remaining: Int)
    case listening(elapsed: Int)
    case success(deviceID: String?)
    case failed(String)

    var isBusy: Bool {
        switch self {
        case .holding, .listening: return true
        default: return false
        }
    }
}

// MARK: - Pair Nanoleaf sheet

/// Polar "Pair Nanoleaf" sheet: 1 found on your network, 2 open the light's
/// pairing window, with a countdown, 3 room assignment, plus success, failure
/// and retry. The next action is always in the bar at the bottom, clear of the
/// keyboard. Uses `LightManager.pairNanoleaf` unchanged.
struct NanoleafPairingView: View {
    @EnvironmentObject private var manager: LightManager
    @Environment(\.dismiss) private var dismiss

    /// Candidate chosen in Add lights, if any.
    var candidate: NanoleafCandidate? = nil
    /// Room offered first in step 3.
    var preferredRoomID: UUID? = nil
    /// Set by Add lights, which has one destination for everything it adds and
    /// saves nothing until it finishes. Choosing a room here changes that
    /// destination instead of moving the light now.
    var destination: Binding<UUID?>? = nil
    /// The rooms on offer, including ones Add lights has not saved yet.
    var roomChoices: [Room]? = nil
    /// Called with the new light's id after a successful pairing.
    var onPaired: ((String) -> Void)? = nil
    /// Address to pre-fill when there is no mDNS candidate (a known light
    /// whose controller needs pairing again).
    var initialHost: String = ""
    /// Starts in a given phase; used by the render review only.
    var initialPhase: NanoleafPairingPhase = .ready

    @State private var host: String = ""
    @State private var port: String = "16021"
    @State private var serviceID: String? = nil
    @State private var phase: NanoleafPairingPhase = .ready
    @State private var roomID: UUID? = nil
    @State private var attempt: Task<Void, Never>? = nil
    @State private var configured = false
    /// Whether the person picked the room, rather than it being the default.
    @State private var choseRoom = false

    static let supportedModels = "Shapes, Aurora (Light Panels) and Essentials Wi\u{2011}Fi bulbs"

    private var rooms: [Room] { roomChoices ?? manager.rooms }
    private var chosenRoomID: UUID? { destination?.wrappedValue ?? roomID }
    private var selectedCandidate: NanoleafCandidate? {
        manager.nanoleafCandidates.first { $0.id == serviceID } ?? (candidate?.id == serviceID ? candidate : nil)
    }
    /// From what the light advertises, or what it said when it was paired.
    private var guide: NanoleafPairingGuide {
        NanoleafPairingGuide(family: NanoleafProductFamily(model: selectedCandidate?.model)
                             ?? manager.devices.first { $0.brand == .nanoleaf && $0.address == host }?.nanoleafFamily)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            PolarSheetHeader(title: "Pair Nanoleaf", detail: headerDetail, doneTitle: "Close") { close() }
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if manager.isDemoMode {
                        demoNote
                    }
                    resultCards
                    stepFound
                    stepHold
                    stepRoom
                }
                .padding(PolarSpacing.md)
            }
            .scrollDismissesKeyboard(.interactively)
            .safeAreaInset(edge: .bottom, spacing: 0) { actionBar }
        }
        .sheetFrame(minWidth: 420, idealWidth: 520, minHeight: 560, idealHeight: 640)
        .background(Polar.deck)
        .foregroundStyle(Polar.chalk)
        .interactiveDismissDisabled(phase.isBusy)
        .onAppear(perform: configure)
        .onDisappear { attempt?.cancel() }
        .managedActionConfirmations(manager)
    }

    // MARK: Header

    private var headerDetail: String {
        if let c = selectedCandidate {
            return [c.name, c.model.map { "\($0)" }, "mDNS"].compactMap { $0 }.joined(separator: " \u{00B7} ")
        }
        return host.isEmpty ? Self.supportedModels : "\(host) \u{00B7} manual address"
    }

    /// Always on screen, whatever the text size or keyboard: start, stop
    /// trying, try again, or finish.
    private var actionBar: some View {
        Group {
            switch phase {
            case .ready:
                Button { start() } label: { Text("Start pairing").frame(maxWidth: .infinity) }
                    .buttonStyle(PolarButtonStyle(kind: .prominent))
                    .disabled(!canStart)
                    .accessibilityHint(canStart ? "" : "Choose a controller or type its address first")
            case .holding, .listening:
                Button { stop() } label: { Text("Stop trying").frame(maxWidth: .infinity) }
                    .buttonStyle(PolarButtonStyle(kind: .quiet))
            case .success:
                Button { close() } label: { Text("Done").frame(maxWidth: .infinity) }
                    .buttonStyle(PolarFilledButtonStyle(fill: Polar.mint))
            case .failed:
                Button { start() } label: { Text("Try again").frame(maxWidth: .infinity) }
                    .buttonStyle(PolarButtonStyle(kind: .prominent))
                    .disabled(!canStart)
            }
        }
        .accessibilityIdentifier("pairing-action")
        .padding(.horizontal, PolarSpacing.md)
        .padding(.vertical, 10)
        .background(Polar.desk)
        .overlay(alignment: .top) { Rectangle().fill(Polar.ruleSoft).frame(height: 1) }
        .polarPinnedBar()
    }

    private var demoNote: some View {
        Label("Sample Room is open. Leave it to pair a real controller; nothing is sent from here.",
              systemImage: "testtube.2")
            .font(.polarUI(12))
            .foregroundStyle(Polar.pending)
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10).fill(Polar.pending.opacity(0.10)))
    }

    // MARK: Step 1

    private var stepFound: some View {
        stepCard(number: 1, active: phase == .ready) {
            VStack(alignment: .leading, spacing: 8) {
                Text(selectedCandidate == nil ? "Choose the controller" : "Found on your network")
                    .font(.polarUI(14, weight: .semibold))
                if let c = selectedCandidate {
                    Text("\(c.name)\(c.model.map { " (\($0))" } ?? "") \u{00B7} \(c.endpoint.host)")
                        .font(.polarUI(12))
                        .foregroundStyle(Polar.meter)
                }
                let others = manager.nanoleafCandidates.filter { $0.id != serviceID }
                if !others.isEmpty && !phase.isBusy {
                    ForEach(others) { item in
                        Button {
                            pick(item)
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Label(item.name, systemImage: "hexagon.fill")
                                Text(item.endpoint.host).font(.polarMono(11)).foregroundStyle(Polar.meter)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .buttonStyle(PolarButtonStyle(kind: .quiet, compact: true))
                    }
                }
                if selectedCandidate == nil {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 8) {
                            hostField.frame(minWidth: 220)
                            portField.frame(width: 84)
                        }
                        VStack(alignment: .leading, spacing: 8) {
                            hostField
                            portField
                        }
                    }
                    .disabled(phase.isBusy)
                    if manager.nanoleafCandidates.isEmpty {
                        Text(manager.nanoleafDiscoveryError ?? "Looking for \(Self.supportedModels). You can also type the address shown in the Nanoleaf app or by your router.")
                            .font(.polarUI(12))
                            .foregroundStyle(Polar.meter)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }

    private var hostField: some View {
        TextField("IP address or local hostname", text: $host)
            .textFieldStyle(.roundedBorder)
            .networkAddressEntry()
            .frame(minHeight: PolarTouch.minimum)
            .accessibilityLabel("Controller address")
            .accessibilityIdentifier("pairing-host")
    }

    private var portField: some View {
        TextField("Port", text: $port)
            .textFieldStyle(.roundedBorder)
            .networkAddressEntry()
            .frame(minHeight: PolarTouch.minimum)
            .accessibilityLabel("Port")
    }

    // MARK: Step 2

    private var stepHold: some View {
        stepCard(number: 2, active: phase.isBusy) {
            VStack(alignment: .leading, spacing: 10) {
                Text(guide.title)
                    .font(.polarUI(14, weight: .semibold))
                    .fixedSize(horizontal: false, vertical: true)
                ForEach(guide.steps, id: \.self) { step in
                    Text(step)
                        .font(.polarUI(12))
                        .foregroundStyle(Polar.meter)
                        .fixedSize(horizontal: false, vertical: true)
                }
                switch phase {
                case .holding(let remaining):
                    countdown(clock: remaining, fraction: Double(NanoleafPairingSchedule.holdSeconds - remaining) / Double(NanoleafPairingSchedule.windowSeconds),
                              caption: guide.waiting)
                case .listening(let elapsed):
                    countdown(clock: NanoleafPairingSchedule.windowSeconds - elapsed,
                              fraction: Double(elapsed) / Double(NanoleafPairingSchedule.windowSeconds),
                              caption: "Listening for auth token\u{2026}")
                default:
                    EmptyView()
                }
            }
        }
    }

    private func countdown(clock: Int, fraction: Double, caption: String) -> some View {
        HStack(alignment: .center, spacing: 14) {
            Text(NanoleafPairingSchedule.clock(clock))
                .font(.polarMono(26, weight: .bold))
                .foregroundStyle(Polar.accent)
                .monospacedDigit()
            VStack(alignment: .leading, spacing: 6) {
                GeometryReader { proxy in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Polar.raised)
                        Capsule()
                            .fill(LinearGradient(colors: [Polar.accent, Polar.mint], startPoint: .leading, endPoint: .trailing))
                            .frame(width: max(6, proxy.size.width * min(max(fraction, 0), 1)))
                    }
                }
                .frame(height: 6)
                Text(caption)
                    .font(.polarUI(12))
                    .foregroundStyle(Polar.meter)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(caption) \(clock) seconds left")
    }

    // MARK: Result

    @ViewBuilder
    private var resultCards: some View {
        switch phase {
        case .success:
            resultCard(title: "Paired", tint: Polar.mint, detail: successDetail)
        case .failed(let message):
            resultCard(title: "Not paired", tint: Polar.attention, detail: message)
        default:
            EmptyView()
        }
    }

    private var successDetail: String {
        let place = roomName.map { destination == nil ? " It\u{2019}s in \($0)." : " It goes to \($0) when you finish adding lights." } ?? ""
        // Pairing is stored with the controller, not with the room, so
        // cancelling setup afterwards does not undo it.
        let persists = destination == nil ? "" : " It stays paired even if you cancel setup."
        return "The controller answered and LumenDesk can control it.\(place)\(persists)"
    }

    private func resultCard(title: String, tint: Color, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.polarUI(14, weight: .semibold))
                .foregroundStyle(tint)
            Text(detail)
                .font(.polarUI(12))
                .foregroundStyle(Polar.meter)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Polar.stage))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(tint.opacity(0.4), lineWidth: 1))
        .accessibilityElement(children: .combine)
    }

    // MARK: Step 3

    private var stepRoom: some View {
        stepCard(number: 3, active: { if case .success = phase { return true } else { return false } }()) {
            VStack(alignment: .leading, spacing: 10) {
                Text("Room assignment")
                    .font(.polarUI(14, weight: .semibold))
                if rooms.isEmpty {
                    Text(destination == nil
                         ? "You have no rooms yet. Add lights makes one; until then this light has no room."
                         : "Choose or make its room in the next step of Add lights.")
                        .font(.polarUI(12))
                        .foregroundStyle(Polar.meter)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    if destination != nil {
                        Text("The same room as everything else you\u{2019}re adding. Nothing moves until you finish.")
                            .font(.polarUI(12))
                            .foregroundStyle(Polar.meter)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    FlowChips(items: rooms.map { ($0.id, $0.name) }, selected: chosenRoomID, choose: choose)
                }
            }
        }
    }

    private var roomName: String? { rooms.first { $0.id == chosenRoomID }?.name }

    private func choose(_ id: UUID) {
        choseRoom = true
        if let destination {
            destination.wrappedValue = id
            return
        }
        roomID = id
        if case .success(let deviceID?) = phase { manager.assign(lightIDs: [deviceID], toRoom: id) }
    }

    // MARK: Step card

    private func stepCard<Content: View>(number: Int, active: Bool, @ViewBuilder content: () -> Content) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text("\(number)")
                .font(.polarMono(12, weight: .bold))
                .foregroundStyle(active ? .white : Polar.meter)
                // The circle is a fixed drawing, so the number stays inside it.
                .dynamicTypeSize(...DynamicTypeSize.xLarge)
                .frame(width: 24, height: 24)
                .background(Circle().fill(active ? Polar.accentFill : Polar.raised))
            content()
            Spacer(minLength: 0)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(active ? Polar.raised.opacity(0.7) : Polar.desk))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .stroke(active ? Polar.accent.opacity(0.7) : Polar.ruleSoft, lineWidth: 1))
    }

    // MARK: Actions

    private var canStart: Bool {
        !manager.isDemoMode && !phase.isBusy && !host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func configure() {
        guard !configured else { return }
        configured = true
        if let candidate {
            pick(candidate)
        } else if !initialHost.isEmpty {
            host = initialHost
        }
        roomID = preferredRoomID ?? manager.rooms.first?.id
        phase = initialPhase
        if !manager.isDemoMode { manager.findLights() }
    }

    private func pick(_ item: NanoleafCandidate) {
        host = item.endpoint.host
        port = String(item.endpoint.port)
        serviceID = item.id
        if !phase.isBusy { phase = .ready }
    }

    private func close() {
        attempt?.cancel()
        attempt = nil
        dismiss()
    }

    private func stop() {
        attempt?.cancel()
        attempt = nil
        phase = .ready
    }

    /// Puts a newly paired light in its room. One paired again keeps the room
    /// it was in unless a different one was picked here.
    private func settle(_ device: LightDevice) {
        if !choseRoom, let current = manager.room(forLightID: device.id) {
            roomID = current.id
        } else if let roomID {
            manager.assign(lightIDs: [device.id], toRoom: roomID)
        }
    }

    private func start() {
        guard canStart else { return }
        // Validate before the countdown, so a typo fails now rather than
        // after seven seconds of holding the button.
        guard let endpoint = NanoleafPairingSchedule.endpoint(host: host, port: port) else {
            phase = .failed(NanoleafError.invalidAddress.localizedDescription)
            return
        }
        let targetHost = endpoint.host
        let portNumber = endpoint.port
        let service = serviceID
        attempt?.cancel()
        attempt = Task { @MainActor in
            for remaining in stride(from: NanoleafPairingSchedule.holdSeconds, to: 0, by: -1) {
                phase = .holding(remaining: remaining)
                do { try await Task.sleep(nanoseconds: 1_000_000_000) } catch { return }
            }
            var elapsed = NanoleafPairingSchedule.holdSeconds
            while !Task.isCancelled {
                phase = .listening(elapsed: elapsed)
                do {
                    try await manager.pairNanoleaf(host: targetHost, port: portNumber, serviceID: service)
                    let device = manager.devices.first { $0.brand == .nanoleaf && $0.address == targetHost }
                    if let device {
                        if destination == nil { settle(device) }
                        onPaired?(device.id)
                    }
                    phase = .success(deviceID: device?.id)
                    ScreenReader.announce("Paired")
                    return
                } catch {
                    let failure = error as? NanoleafError ?? .unavailable
                    guard NanoleafPairingSchedule.shouldRetry(failure, elapsedSeconds: elapsed) else {
                        phase = .failed(failure == .pairingWindowClosed
                                        ? guide.retry
                                        : failure.localizedDescription)
                        ScreenReader.announce("Not paired")
                        return
                    }
                    for _ in 0..<NanoleafPairingSchedule.retryInterval {
                        do { try await Task.sleep(nanoseconds: 1_000_000_000) } catch { return }
                        elapsed += 1
                        phase = .listening(elapsed: elapsed)
                    }
                }
            }
        }
    }
}

/// Wrapping row of selectable chips (rooms in pairing and Add lights).
struct FlowChips<ID: Hashable>: View {
    let items: [(ID, String)]
    let selected: ID?
    let choose: (ID) -> Void

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 132), spacing: 6, alignment: .leading)],
                  alignment: .leading, spacing: 6) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                let isChosen = selected == item.0
                Button(item.1) { choose(item.0) }
                    .buttonStyle(PolarButtonStyle(kind: isChosen ? .selected : .quiet, compact: true))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(isChosen ? .isSelected : [])
            }
        }
    }
}

/// A solid, full-width action in a custom colour (the mint Done).
struct PolarFilledButtonStyle: ButtonStyle {
    var fill: Color

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.polarUI(13, weight: .semibold))
            .foregroundStyle(Polar.stage)
            .padding(.vertical, 8)
            .padding(.horizontal, 14)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(fill.opacity(configuration.isPressed ? 0.8 : 1)))
            .frame(minWidth: PolarTouch.minimum, minHeight: PolarTouch.minimum)
            .contentShape(Rectangle())
    }
}

extension View {
    /// A field for an address: no capitals, no autocorrection, and a keyboard
    /// that has a Return key as well as digits and dots.
    func networkAddressEntry() -> some View {
        #if os(iOS)
        return self
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .keyboardType(.numbersAndPunctuation)
            .submitLabel(.done)
        #else
        return self
        #endif
    }
}
