import SwiftUI
#if os(macOS)
import AppKit
import UniformTypeIdentifiers
#else
import UIKit
#endif

@main
struct LumenDeskApp: App {
    @StateObject private var manager = LumenDeskApp.makeManager()

    /// The app's one manager. A debug build launched by the UI tests gets one
    /// with simulated lights and storage of its own.
    @MainActor
    private static func makeManager() -> LightManager {
        #if DEBUG
        if let fixture = UITestFixture.current { return fixture.makeManager() }
        #endif
        return LightManager()
    }

    private static var viewDefaults: UserDefaults {
        #if DEBUG
        if let fixture = UITestFixture.current { return fixture.defaults }
        #endif
        return .standard
    }

    var body: some Scene {
        #if os(macOS)
        macScenes
        #else
        WindowGroup {
            RootView()
                .environmentObject(manager)
                .defaultAppStorage(Self.viewDefaults)
                .preferredColorScheme(.dark)
        }
        #endif
    }

    #if os(macOS)
    @SceneBuilder private var macScenes: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(manager)
                .frame(minWidth: 760, minHeight: 560)
                .preferredColorScheme(.dark)
        }
        .windowResizability(.automatic)
        .commands {
            LumenDeskCommands(manager: manager)
            CommandGroup(after: .importExport) {
                Button("Back Up Rooms & Looks\u{2026}") { exportConfiguration() }
                Button("Restore Rooms & Looks\u{2026}") { importConfiguration() }
            }
            CommandGroup(replacing: .undoRedo) {
                Button("Undo Light Change") { manager.undo() }
                    .keyboardShortcut("z", modifiers: .command)
                    .disabled(!manager.canUndo)
                Button("Redo Light Change") { manager.redo() }
                    .keyboardShortcut("z", modifiers: [.command, .shift])
                    .disabled(!manager.canRedo)
            }
        }

        Settings {
            RoomCanvasSettingsView(style: .toolbarTabs)
                .environmentObject(manager)
                .preferredColorScheme(.dark)
                .managedActionConfirmations(manager, window: .settings)
        }

        MenuBarExtra {
            MenuBarPopoverView()
                .environmentObject(manager)
                .preferredColorScheme(.dark)
        } label: {
            LumenMark(size: 16, monochrome: true)
                .foregroundStyle(moodColor)
        }
        .menuBarExtraStyle(.window)
    }

    // MARK: - Mood ring colour for the menu-bar icon

    private var moodColor: Color {
        let on = manager.devices.filter { $0.isOn }
        guard !on.isEmpty else { return .yellow }
        let hsbs = on.map { $0.color.hsbComponents }
        let avgH = hsbs.reduce(0.0) { $0 + $1.h } / Double(on.count)
        let avgS = hsbs.reduce(0.0) { $0 + $1.s } / Double(on.count)
        let avgB = on.reduce(0.0) { $0 + $1.brightness } / Double(on.count)
        return Color(hue: avgH, saturation: avgS, brightness: max(0.6, avgB))
    }

    // MARK: - Export / Import

    private func exportConfiguration() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "LumenDesk-Rooms-and-Looks.json"
        panel.title = "Back Up Rooms & Looks"
        // Dismissing the panel is a cancel, not a failure.
        guard panel.runModal() == .OK, let url = panel.url else { return }
        manager.exportConfiguration(to: url)
    }

    private func importConfiguration() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.title = "Restore Rooms & Looks"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard let data = try? Data(contentsOf: url) else {
            manager.publishError("Restore failed \u{2014} could not read \u{201C}\(url.lastPathComponent)\u{201D}.")
            return
        }

        manager.requestConfigurationImport(data, fileName: url.lastPathComponent)
    }
    #endif
}

// MARK: - Root

/// Decides between the first-run guided setup and the main app. The
/// `hasOnboarded` flag is persisted, so the walkthrough only ever appears on a
/// fresh install (or after the user resets it).
struct RootView: View {
    @EnvironmentObject var manager: LightManager
    @AppStorage("LumenDesk.hasOnboarded.v1") private var hasOnboarded = false
    @AppStorage(AppPreferenceKey.quietInterface) private var quietInterface = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        RoomCanvasShellView(
            startInSetup: !hasOnboarded,
            onPrepared: { hasOnboarded = true }
        )
        .animation(reduceMotion || quietInterface ? nil : .easeInOut(duration: 0.18), value: hasOnboarded)
        .managedActionConfirmations(manager)
        // Add lights owns a first run's first search, and with it the system's
        // Local Network prompt, so nothing touches the network before then.
        .onAppear { manager.resumeWorkspace() }
        .onChange(of: hasOnboarded) { _ in manager.resumeWorkspace() }
        .onChange(of: manager.isDemoMode) { _ in manager.resumeWorkspace() }
        .onChange(of: scenePhase, perform: phaseChanged)
    }

    private func phaseChanged(_ phase: ScenePhase) {
        switch phase {
        case .background:
            #if os(iOS)
            // iOS stops the microphone and every timer behind a locked screen
            // or another app. The lights are put back while there is time to.
            BackgroundGrace.run { manager.suspendLiveShows() }
            #endif
        case .active:
            manager.retryDiscoveryAfterReturning()
        default:
            break
        }
    }
}

#if os(iOS)
/// Asks iOS for a moment to finish what `work` starts, so the packets that
/// restore a room leave before the app is suspended.
@MainActor
private final class BackgroundGrace {
    private var task = UIBackgroundTaskIdentifier.invalid

    static func run(seconds: Double = 2, _ work: () -> Void) {
        let grace = BackgroundGrace()
        grace.task = UIApplication.shared.beginBackgroundTask(withName: "Restore lights") { grace.end() }
        work()
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { grace.end() }
    }

    private func end() {
        guard task != .invalid else { return }
        UIApplication.shared.endBackgroundTask(task)
        task = .invalid
    }
}
#endif

private struct ConfirmationPresentationModifier: ViewModifier {
    @ObservedObject var coordinator: ConfirmationCoordinator
    let window: ConfirmationCoordinator.Presenter.Window
    @State private var id = UUID()

    func body(content: Content) -> some View {
        // `alert(item:)` still backs this: the title, wording and role all
        // come from the request.
        content.alert(item: Binding(
            get: { coordinator.isFrontmostPresenter(id) ? coordinator.pendingRequest : nil },
            // SwiftUI also clears this when a sheet opens over the view, which
            // is not an answer: only the view on top may take one.
            set: { if $0 == nil, coordinator.isFrontmostPresenter(id) { coordinator.dismissPendingRequest() } }
        )) { request in
            Alert(
                title: Text(request.title),
                message: Text(request.message),
                primaryButton: request.isDestructive
                    ? .destructive(Text(request.confirmTitle), action: coordinator.confirmPendingRequest)
                    : .default(Text(request.confirmTitle), action: coordinator.confirmPendingRequest),
                secondaryButton: .cancel(coordinator.cancelPendingRequest)
            )
        }
        .onAppear { coordinator.registerPresenter(id, in: window) }
        .onDisappear { coordinator.unregisterPresenter(id) }
    }
}

extension View {
    /// Shows this app's pending confirmations. Every sheet that can ask for
    /// one needs this: an alert on the view behind a sheet never appears.
    func managedActionConfirmations(_ manager: LightManager,
                                    window: ConfirmationCoordinator.Presenter.Window = .main) -> some View {
        modifier(ConfirmationPresentationModifier(coordinator: manager.confirmationCoordinator, window: window))
    }
}
