import SwiftUI
import Foundation
import UniformTypeIdentifiers

struct RoomLookBackupDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }

    var data: Data

    init(data: Data = Data()) {
        self.data = data
    }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else {
            throw CocoaError(.fileReadCorruptFile)
        }
        self.data = data
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

/// The Settings tabs, in the artboard's order.
enum SettingsTab: String, CaseIterable, Identifiable {
    case general = "General"
    case livePrivacy = "Live privacy"
    case backup = "Backup"
    case sampleRoom = "Sample Room"
    case network = "Network"
    case debugLog = "Debug log"
    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .general: return "gearshape"
        case .livePrivacy: return "hand.raised"
        case .backup: return "externaldrive"
        case .sampleRoom: return "testtube.2"
        case .network: return "network"
        case .debugLog: return "ladybug"
        }
    }

    /// What is behind it, for the list on iOS.
    var detail: String {
        switch self {
        case .general: return "Confirmations and motion"
        case .livePrivacy: return "How Live listens"
        case .backup: return "Back up, restore, recently deleted"
        case .sampleRoom: return "Simulated lights to try things on"
        case .network: return "Find lights, pair Nanoleaf"
        case .debugLog: return "What LumenDesk did this session"
        }
    }
}

/// Polar Settings. In the macOS Settings scene (⌘,) it uses the system's
/// toolbar tabs, and in a macOS sheet the same tabs as a pill bar. On iOS it
/// is a list, so all six pages can be seen and reached at any width.
struct RoomCanvasSettingsView: View {
    enum Style { case toolbarTabs, pillTabs }

    @EnvironmentObject private var manager: LightManager
    @AppStorage(AppPreferenceKey.subduedLighting) private var subduedLighting = false
    @AppStorage(AppPreferenceKey.quietInterface) private var quietInterface = false
    @AppStorage(AppPreferenceKey.confirmationPolicy) private var confirmationPolicy = ConfirmationPolicy.balanced.rawValue
    @AppStorage(AppPreferenceKey.audioPrivacyAcknowledged) private var audioAcknowledged = false
    @State private var backupDocument: RoomLookBackupDocument = RoomLookBackupDocument()
    @State private var exportingBackup: Bool = false
    @State private var importingBackup: Bool = false
    @State private var backupStatus: String? = nil
    @State private var tab: SettingsTab
    @State private var path: [SettingsTab]
    @State private var pairingNanoleaf = false
    @Environment(\.dismiss) private var dismiss
    let style: Style
    let showsDone: Bool

    init(style: Style = .pillTabs, initialTab: SettingsTab? = nil, showsDone: Bool = false) {
        self.style = style
        self.showsDone = showsDone
        _tab = State(initialValue: initialTab ?? .general)
        _path = State(initialValue: initialTab.map { [$0] } ?? [])
    }

    var body: some View {
        Group {
            if style == .toolbarTabs {
                TabView(selection: $tab) {
                    ForEach(SettingsTab.allCases) { item in
                        page(item)
                            .tabItem { Label(item.rawValue, systemImage: item.symbol) }
                            .tag(item)
                    }
                }
                .frame(width: 560, height: 440)
            } else {
                #if os(iOS)
                list
                #else
                VStack(spacing: 0) {
                    pillBar
                    page(tab)
                }
                #endif
            }
        }
        .background(Polar.stage)
        .foregroundStyle(Polar.chalk)
        .font(.polarUI(13))
        .navigationTitle("Settings")
        .fileExporter(
            isPresented: $exportingBackup,
            document: backupDocument,
            contentType: .json,
            defaultFilename: "LumenDesk-Rooms-and-Looks"
        ) { result in
            switch result {
            case .success(let url):
                backupStatus = "Saved \(url.lastPathComponent)"
            case .failure(let error):
                reportDocumentError(error, action: "Backup")
            }
        }
        .fileImporter(isPresented: $importingBackup, allowedContentTypes: [.json]) { result in
            switch result {
            case .success(let url):
                restoreBackup(from: url)
            case .failure(let error):
                reportDocumentError(error, action: "Restore")
            }
        }
    }

    #if os(iOS)
    private var list: some View {
        NavigationStack(path: $path) {
            List(SettingsTab.allCases) { item in
                NavigationLink(value: item) {
                    Label {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.rawValue).font(.polarUI(17))
                            Text(item.detail).font(.polarUI(13)).foregroundStyle(Polar.meter)
                        }
                    } icon: {
                        Image(systemName: item.symbol).foregroundStyle(Polar.select)
                    }
                    .frame(minHeight: PolarTouch.minimum)
                }
                .listRowBackground(Polar.desk)
                .accessibilityIdentifier("settings-\(item.rawValue)")
            }
            .scrollContentBackground(.hidden)
            .background(Polar.stage)
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { doneItem }
            .navigationDestination(for: SettingsTab.self) { item in
                page(item)
                    .navigationTitle(item.rawValue)
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar { doneItem }
            }
        }
    }

    @ToolbarContentBuilder
    private var doneItem: some ToolbarContent {
        ToolbarItem(placement: .confirmationAction) {
            if showsDone {
                Button("Done") { dismiss() }.accessibilityIdentifier("settings-done")
            }
        }
    }
    #endif

    private var pillBar: some View {
        // Done has its own space at the end of the bar, so it never covers a
        // tab, and the tabs scroll in what is left when they don't fit.
        HStack(spacing: 8) {
            ViewThatFits(in: .horizontal) {
                pills
                ScrollView(.horizontal, showsIndicators: true) {
                    pills.padding(.horizontal, 12)
                }
            }
            .frame(maxWidth: .infinity)
            if showsDone {
                Button("Done") { dismiss() }
                    .buttonStyle(PolarButtonStyle(kind: .quiet, compact: true))
                    .keyboardShortcut(.cancelAction)
                    .layoutPriority(1)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(Polar.desk)
        .overlay(alignment: .bottom) { Rectangle().fill(Polar.ruleSoft).frame(height: 1) }
    }

    private var pills: some View {
        HStack(spacing: 6) {
            ForEach(SettingsTab.allCases) { item in
                Button(item.rawValue) { tab = item }
                    .buttonStyle(PolarButtonStyle(kind: tab == item ? .prominent : .quiet, compact: true))
                    .accessibilityAddTraits(tab == item ? .isSelected : [])
            }
        }
    }

    private func page(_ item: SettingsTab) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: PolarSpacing.md) {
                #if os(macOS)
                Text(item.rawValue)
                    .font(.polarDisplay(22, weight: .bold))
                #endif
                switch item {
                case .general: generalPage
                case .livePrivacy: livePrivacyPage
                case .backup: backupPage
                case .sampleRoom: sampleRoomPage
                case .network: networkPage
                case .debugLog: DebugLogSettingsPage(log: manager.debugLog)
                }
            }
            .frame(maxWidth: 520, alignment: .leading)
            .padding(.horizontal, PolarSpacing.lg)
            .padding(.vertical, PolarSpacing.lg)
            .frame(maxWidth: .infinity)
        }
        .background(Polar.stage)
    }

    private func card<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) { content() }
            .polarPanel(fill: Polar.desk, radius: Polar.radiusCard, padding: 14)
    }

    private func footnote(_ text: String) -> some View {
        Text(text)
            .font(.polarUI(12))
            .foregroundStyle(Polar.meter)
            .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: Pages

    private var generalPage: some View {
        VStack(alignment: .leading, spacing: PolarSpacing.sm) {
            card {
                HStack {
                    Text("Confirmation policy")
                    Spacer()
                    Picker("Confirmation policy", selection: $confirmationPolicy) {
                        ForEach(ConfirmationPolicy.allCases) { policy in
                            Text(policy.title).tag(policy.rawValue)
                        }
                    }
                    .labelsHidden()
                    .fixedSize()
                }
                HStack {
                    Text("Quiet interface")
                    Spacer()
                    Toggle("Quiet interface", isOn: $quietInterface)
                        .toggleStyle(.switch)
                        .labelsHidden()
                        .tint(Polar.accentFill)
                }
                footnote("Reduces decorative motion. System accessibility settings remain authoritative.")
                HStack {
                    Text("Subdued lighting")
                    Spacer()
                    Toggle("Subdued lighting", isOn: $subduedLighting)
                        .toggleStyle(.switch)
                        .labelsHidden()
                        .tint(Polar.accentFill)
                }
                footnote("Softens the glow on screen. The lights stay at their current levels.")
            }
            #if os(iOS)
            footnote("Local-first \u{00B7} no vendor cloud accounts.")
            #else
            HStack(spacing: 4) {
                footnote("Local-first \u{00B7} no vendor cloud accounts. Keyboard:")
                Text("\u{2318},")
                    .font(.polarMono(10, weight: .semibold))
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(RoundedRectangle(cornerRadius: 4).fill(Polar.raised))
            }
            #endif
        }
    }

    private var livePrivacyPage: some View {
        VStack(alignment: .leading, spacing: PolarSpacing.sm) {
            card {
                HStack {
                    Text("I understand local audio analysis")
                    Spacer()
                    Toggle("I understand local audio analysis", isOn: $audioAcknowledged)
                        .toggleStyle(.switch)
                        .labelsHidden()
                        .tint(Polar.accentFill)
                }
                footnote("Live analyzes audio on this device and does not keep recordings.")
                footnote(LiveGuidance.instructions(for: .platform))
                Button("Open Privacy Settings") {
                    PlatformOpener.openSettings(macPane: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
                }
                .buttonStyle(PolarButtonStyle(kind: .quiet, compact: true))
            }
        }
    }

    private var backupPage: some View {
        VStack(alignment: .leading, spacing: PolarSpacing.sm) {
            card {
                PolarToolRow(spacing: 10) {
                    Button("Back Up\u{2026}") { prepareBackup() }
                        .buttonStyle(PolarButtonStyle(kind: .prominent, compact: true))
                    Button("Restore\u{2026}") { importingBackup = true }
                        .buttonStyle(PolarButtonStyle(kind: .quiet, compact: true))
                }
                footnote("Exports a portable JSON backup of rooms, Looks, light names, favorites and spatial layouts. Restoring asks before replacing anything.")
                if let backupStatus {
                    Label(backupStatus, systemImage: "checkmark.circle")
                        .font(.polarUI(12, weight: .semibold))
                        .foregroundStyle(Polar.mint)
                }
            }
            if let report = manager.importReport { importCard(report) }
            if !manager.recentlyDeleted.isEmpty { recentlyDeletedCard }
        }
    }

    /// How the last restore went. It stays until the next one, so the result
    /// can be read after the file picker and the question have gone.
    private func importCard(_ report: ConfigurationImportReport) -> some View {
        let color = report.succeeded ? Polar.mint
            : (report.outcome == .cancelled || report.outcome == .ready ? Polar.meter : Polar.attention)
        let symbol = report.succeeded ? "checkmark.circle.fill"
            : (report.outcome == .cancelled || report.outcome == .ready ? "info.circle" : "exclamationmark.triangle.fill")
        return card {
            Label {
                VStack(alignment: .leading, spacing: 3) {
                    Text(report.title).font(.polarUI(13, weight: .semibold))
                    Text(report.detail).font(.polarUI(12)).foregroundStyle(Polar.meter)
                }
                .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: symbol).foregroundStyle(color)
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("import-report")
        }
    }

    private var recentlyDeletedCard: some View {
        card {
            PolarSectionLabel("Recently deleted")
            ForEach(manager.recentlyDeleted) { item in
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.name).font(.polarUI(14, weight: .semibold))
                        Text("\(item.kind) \u{00B7} \(item.lightCount) light\(item.lightCount == 1 ? "" : "s") \u{00B7} \(item.deletedAt.formatted(date: .abbreviated, time: .shortened))")
                            .font(.polarUI(12))
                            .foregroundStyle(Polar.meter)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    Button("Put back") { manager.restoreDeleted(item) }
                        .buttonStyle(PolarButtonStyle(kind: .quiet, compact: true))
                        .accessibilityLabel("Put back \(item.name)")
                }
            }
            footnote("The last \(DeletedItem.limit) deleted rooms and Looks are kept here. A room comes back with its lights and their places; a light that has since moved to another room stays there.")
        }
    }

    private var sampleRoomPage: some View {
        VStack(alignment: .leading, spacing: PolarSpacing.sm) {
            card {
                if manager.isDemoMode {
                    Label("No physical lights are being controlled", systemImage: "checkmark.shield")
                        .foregroundStyle(Polar.mint)
                    PolarToolRow(spacing: 10) {
                        Button("Reset Sample Room") { manager.resetDemoMode() }
                            .buttonStyle(PolarButtonStyle(kind: .quiet, compact: true))
                        Button("Return to live rooms") { manager.exitDemoMode() }
                            .buttonStyle(PolarButtonStyle(kind: .prominent, compact: true))
                    }
                } else {
                    Button("Open Sample Room") { manager.enterDemoMode() }
                        .buttonStyle(PolarButtonStyle(kind: .prominent, compact: true))
                    footnote("The Sample Room is isolated from discovered lights and saved rooms.")
                }
            }
        }
    }

    private var networkPage: some View {
        VStack(alignment: .leading, spacing: PolarSpacing.sm) {
            // Pair and the light list sit under this card, so it keeps the
            // height it will have when the search ends.
            DiscoveryOutcomeCard(tryAgain: { manager.findLights() }, keepsItsHeight: true)
            card {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Nanoleaf controllers")
                        Text(NanoleafPairingView.supportedModels)
                            .font(.polarUI(12))
                            .foregroundStyle(Polar.meter)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer()
                    Button("Pair\u{2026}") { pairingNanoleaf = true }
                        .buttonStyle(PolarButtonStyle(kind: .quiet, compact: true))
                        .disabled(manager.isDemoMode)
                        .accessibilityLabel("Pair a Nanoleaf controller")
                        .accessibilityIdentifier("pair-nanoleaf")
                }
                if manager.isDemoMode {
                    footnote("Sample Room is open, so LumenDesk isn't talking to the network.")
                }
            }
            if !manager.devices.isEmpty {
                card {
                    Text(brandSummary).font(.polarMono(12)).foregroundStyle(Polar.meter)
                    ForEach(manager.devices) { device in
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Image(systemName: device.isStale ? "wifi.slash" : "checkmark.circle.fill")
                                .foregroundStyle(device.isStale ? Polar.attention : Polar.mint)
                                .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(device.label)
                                Text(device.isStale ? "\(device.address) \u{00B7} not answering" : device.address)
                                    .font(.polarMono(12))
                                    .foregroundStyle(Polar.meter)
                            }
                            .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
            }
            footnote("LumenDesk talks to LIFX, Govee and Nanoleaf directly on your local network. There's no bridge or cloud account.")
        }
        // Network is a pushed page on iPhone, so pairing is presented from here.
        .sheet(isPresented: $pairingNanoleaf) {
            NanoleafPairingView().environmentObject(manager)
        }
    }

    private var brandSummary: String {
        let counts = Dictionary(grouping: manager.devices, by: \.brand).mapValues(\.count)
        return [LightDevice.Brand.lifx, .govee, .nanoleaf]
            .map { "\($0.displayName) \(counts[$0] ?? 0)" }
            .joined(separator: " \u{00B7} ")
    }

    private func prepareBackup() {
        guard let data = manager.exportConfigurationData() else {
            manager.publishError("Backup failed — LumenDesk could not encode the current Rooms & Looks configuration.")
            return
        }
        backupDocument = RoomLookBackupDocument(data: data)
        backupStatus = nil
        exportingBackup = true
    }

    private func restoreBackup(from url: URL) {
        let hasAccess = url.startAccessingSecurityScopedResource()
        defer { if hasAccess { url.stopAccessingSecurityScopedResource() } }
        do {
            let data = try Data(contentsOf: url)
            backupStatus = nil
            manager.requestConfigurationImport(data, fileName: url.lastPathComponent)
        } catch {
            manager.importReport = ConfigurationImportReport(fileName: url.lastPathComponent, outcome: .unreadable)
        }
    }

    private func reportDocumentError(_ error: Error, action: String) {
        let cocoaError = error as NSError
        guard cocoaError.domain != NSCocoaErrorDomain || cocoaError.code != NSUserCancelledError else { return }
        manager.publishError("\(action) failed — \(error.localizedDescription)")
    }
}

// MARK: - Contextual capability editor

struct ContextualFixtureEditor: View {
    @EnvironmentObject private var manager: LightManager
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var device: LightDevice

    var body: some View {
        NavigationStack {
            // Every light now opens its own Polar light page, which picks
            // the controls for the exact model (see `LightPageModel`).
            LightPageView(device: device, close: { dismiss() })
                .sheetFrame(minWidth: 760, idealWidth: 1040, minHeight: 600, idealHeight: 800)
                .navigationTitle(device.label)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Done") { dismiss() }
                    }
                }
        }
        .font(LumenType.body())
        .foregroundStyle(Lumen.graphite)
    }
}
