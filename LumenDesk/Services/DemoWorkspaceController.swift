import Foundation
import SwiftUI

/// A device-level snapshot used by undo, effects, rehearsals, and workspace
/// transitions. Keeping it value-based prevents demo devices from sharing
/// mutable state with the saved live workspace.
struct LightRuntimeSnapshot {
    let deviceID: String
    let isOn: Bool
    let brightness: Double
    let color: Color
    let kelvin: Int
    let segments: GoveeSegmentState?
    let matrix: LIFXMatrixState?
    var nanoleafAppearance: NanoleafAppearance? = nil
    /// The Shapes design the wall was showing, when LumenDesk owned it.
    var nanoleafDesign: NanoleafPanelDesign? = nil
    /// The white point of a Govee light that was reporting a colour
    /// temperature. Set only on the restore point of a change made
    /// elsewhere, where the colour command alone would bring back RGB.
    var whiteKelvin: Int? = nil
}

/// Owns the isolated demo workspace and the live workspace held while Demo
/// Mode is active. UI-facing publication remains with LightManager; this type
/// owns the workspace transitions and isolation decisions.
@MainActor
final class DemoWorkspaceController {
    static let entryNotice = "Demo workspace is active. No physical lights will be changed."

    struct WorkspaceState {
        var devices: [LightDevice]
        var rooms: [Room]
        var favoriteIDs: Set<String>
        var scenes: [LightingScene]
        var isScanning: Bool
        var scanPhase: String
        var lastScanDate: Date?
        var scanResponseCount: Int
        var statusMessage: String
        var commandError: String?
        var commandErrorUndo: (() -> Void)?
        var commandState: CommandCoordinator.State
        var canUndo: Bool
        var canRedo: Bool
        var collapsedRooms: Set<UUID>
        var lastDeletedRoom: (room: Room, index: Int)?
        var lastDeletedScene: (scene: LightingScene, index: Int)?
        var stalenessGeneration: Int
        var newlyDiscoveredIDs: Set<String>
        var whiteModeDeviceIDs: Set<String>
        var napPhase: NapPhase
        var napSnapshotBrightness: [String: Double]
        var activeEffects: [LightScope: String]
        /// The Live shows among them, each with the source it was using.
        var liveShows: [LiveShow]
        var activityEvents: [ActivityEvent]
        var lastSceneResult: SceneApplicationResult?
        var favoriteOrder: [FavoriteReference]
        var recentColors: [RecentColor]
        var discoveryChanges: [DiscoveryChange]
        var scheduleState: ScheduleEngine.State
        var sceneRevisions: [SceneRevision]
        var sceneDrafts: [UUID: LightingScene]
        var lastActionSummary: String?
        var rehearsalSnapshot: [LightRuntimeSnapshot]
        var rehearsalSceneID: UUID?
        var lookPreview: LookPreview?
        var goveeSegmentStates: [String: GoveeSegmentState]
        var goveeSegmentPresets: [GoveeSegmentPreset]
        var goveeSegmentDrafts: [String: GoveeSegmentState]
        var lifxMatrixDrafts: [String: LIFXMatrixState]
        var lifxMatrixStates: [String: LIFXMatrixState]
        var musicModeConfiguration: MusicModeConfiguration
        var fixtureTopologies: [String: FixtureTopology]
        var customNames: [String: String]
        var knownFixtures: [String: KnownFixture]
        var recentlyDeleted: [DeletedItem]
        var roomMusicPresets: [String: MusicModePreset]
        var favoriteRoomIDs: Set<UUID>
        var favoriteSceneIDs: Set<UUID>
        var customBrightnessPresets: [Double]
        var sunriseHour: Int
        var sunriseMinute: Int
        var sunsetHour: Int
        var sunsetMinute: Int
        var undoStack: [[LightRuntimeSnapshot]]
        var redoStack: [[LightRuntimeSnapshot]]
        var lastChangeTime: [String: Date]
        var razerActiveIDs: Set<String>
        var segmentPreviewIDs: Set<String>
        var scanStartingIDs: Set<String>
        var scanStartingAddresses: [String: String]
        /// Shapes arrangements, designs, sessions and claims on each wall.
        var nanoleafShapes: NanoleafShapesController.WorkspaceSnapshot
    }

    struct DiscoveryResult {
        let responseCount: Int
        var phase: String { "Demo scan complete: \(responseCount) simulated responses" }
    }

    private let now: () -> Date
    private let discoveryDelayNanoseconds: UInt64
    private var liveWorkspace: WorkspaceState?
    private var discoveryTask: Task<Void, Never>?

    private(set) var isActive = false

    var allowsLivePersistence: Bool { !isActive }
    var allowsLiveNetworking: Bool { !isActive }
    var acceptsLiveNetworkCallbacks: Bool { !isActive }

    init(
        now: @escaping () -> Date = Date.init,
        discoveryDelayNanoseconds: UInt64 = 600_000_000
    ) {
        self.now = now
        self.discoveryDelayNanoseconds = discoveryDelayNanoseconds
    }

    func enter(liveWorkspace: WorkspaceState) -> WorkspaceState? {
        guard !isActive else { return nil }
        self.liveWorkspace = liveWorkspace
        isActive = true
        return makeDemoWorkspace(preserving: liveWorkspace)
    }

    func reset(currentWorkspace: WorkspaceState) -> WorkspaceState? {
        guard isActive else { return nil }
        cancelSimulatedDiscovery()
        return makeDemoWorkspace(preserving: currentWorkspace)
    }

    func exit() -> WorkspaceState? {
        guard isActive, var restored = liveWorkspace else { return nil }
        cancelSimulatedDiscovery()
        liveWorkspace = nil
        isActive = false

        // These operations were intentionally cancelled when Demo Mode was
        // entered in the original behavior; resumable effects, nap state, and
        // pending device commands are restored by LightManager after apply.
        restored.isScanning = false
        restored.rehearsalSnapshot = []
        restored.rehearsalSceneID = nil
        restored.lookPreview = nil
        return restored
    }

    func simulateDiscovery(
        devices: [LightDevice],
        completion: @escaping @MainActor (DiscoveryResult) -> Void
    ) {
        guard isActive else { return }
        discoveryTask?.cancel()
        let responseCount = devices.filter { !$0.isStale }.count
        let delay = discoveryDelayNanoseconds
        discoveryTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: delay)
            guard !Task.isCancelled, let self, self.isActive else { return }
            completion(DiscoveryResult(responseCount: responseCount))
        }
    }

    func cancelSimulatedDiscovery() {
        discoveryTask?.cancel()
        discoveryTask = nil
    }

    private func makeDemoWorkspace(preserving current: WorkspaceState) -> WorkspaceState {
        var workspace = current
        let timestamp = now()
        let palette: [Color] = [.orange, .cyan, .purple, .mint, .pink, .yellow]
        let names = ["Luna Lamp", "Desk COB Strip", "Window Wash", "Shelf String Lights", "Floor Lamp", "Corner Uplighter"]
        // The simulated uplighter carries a real H60B0 SKU so the studio's
        // zone rules — including lighting only two zones at a time — can be
        // explored without the lamp.
        let skus: [String?] = [LIFXProductCatalog.lunaSKU, "H619A", nil, "H70C1", nil, "H60B0"]
        let productIDs: [UInt32?] = [219, nil, nil, nil, nil, nil]

        workspace.devices = (0..<6).map { index in
            let device = LightDevice(
                id: "demo:\(index)",
                brand: index.isMultiple(of: 2) ? .lifx : .govee,
                backendID: "SIM-\(index)",
                name: names[index],
                address: "Simulation",
                sku: skus[index],
                productID: productIDs[index],
                isOn: index != 4,
                brightness: 0.35 + Double(index) * 0.1,
                color: palette[index],
                kelvin: 2700 + index * 500
            )
            device.lastSeen = timestamp
            if index == 4 {
                device.isStale = true
                device.lastSeen = timestamp.addingTimeInterval(-600)
            }
            return device
        }

        // A simulated Shapes wall, so the arrangement editor, orientation and
        // per-panel output can be explored without a controller.
        let shapes = LightDevice(
            id: "demo:6",
            brand: .nanoleaf,
            backendID: "SIM-6",
            name: NanoleafShapesDemo.deviceName,
            address: "Simulation",
            sku: "NL42",
            isOn: true,
            brightness: 0.7,
            color: Color(red: 1, green: 0.42, blue: 0.17),
            kelvin: 3000
        )
        shapes.lastSeen = timestamp
        shapes.nanoleafEffects = ["Northern Lights", "Forest", "Beatdrop"]
        workspace.devices.append(shapes)

        // Only the simulated room has a known floor plan. Keep the desk
        // strip and floor lamp by their furniture at every window size.
        let sampleRoom = Room(
            name: "Sample Room",
            lightIDs: workspace.devices.map(\.id),
            fixtureAnchors: [
                "demo:0": PlanAnchor(x: 0.15, y: 0.20),
                "demo:1": PlanAnchor(x: 0.88, y: 0.27),
                "demo:2": PlanAnchor(x: 0.43, y: 0.14),
                "demo:3": PlanAnchor(x: 0.60, y: 0.79),
                "demo:4": PlanAnchor(x: 0.08, y: 0.60),
                "demo:5": PlanAnchor(x: 0.34, y: 0.79),
                shapes.id: PlanAnchor(x: 0.86, y: 0.79)
            ]
        )
        workspace.rooms = [sampleRoom]

        let snapshots = Dictionary(uniqueKeysWithValues: workspace.devices.map { device in
            let hsb = device.color.hsbComponents
            return (device.id, DeviceSnapshot(
                isOn: device.isOn,
                brightness: device.brightness,
                hue: hsb.h,
                saturation: hsb.s,
                kelvin: device.kelvin,
                segments: nil,
                nanoleafDesign: device.brand == .nanoleaf ? NanoleafShapesDemo.design : nil
            ))
        })
        workspace.scenes = [LightingScene(name: "Sample Evening", snapshots: snapshots)]
        workspace.favoriteIDs = []
        workspace.favoriteRoomIDs = []
        workspace.favoriteSceneIDs = []
        workspace.favoriteOrder = []

        workspace.customNames = [:]
        workspace.knownFixtures = [:]
        workspace.recentlyDeleted = []
        workspace.roomMusicPresets = [:]
        workspace.collapsedRooms = []
        workspace.whiteModeDeviceIDs = []
        workspace.customBrightnessPresets = []
        workspace.goveeSegmentStates = [:]
        workspace.goveeSegmentPresets = []
        workspace.goveeSegmentDrafts = [:]
        workspace.lifxMatrixDrafts = [:]
        workspace.segmentPreviewIDs = []
        workspace.lifxMatrixStates = [
            workspace.devices[0].id: .demoLuna(brightness: workspace.devices[0].brightness)
        ]
        workspace.nanoleafShapes = NanoleafShapesController.WorkspaceSnapshot(
            persisted: .init(designs: [shapes.id: NanoleafShapesDemo.design],
                             arrangements: [shapes.id: NanoleafShapesDemo.arrangement]),
            walls: [shapes.id: NanoleafShapesController.simulatedWall(
                NanoleafShapesDemo.arrangement, showing: NanoleafShapesDemo.design,
                effects: shapes.nanoleafEffects)]
        )
        workspace.musicModeConfiguration = .configuration(for: .balanced)
        workspace.musicModeConfiguration.usesSyntheticDemoPattern = true
        workspace.fixtureTopologies = [:]
        workspace.activityEvents = []
        workspace.recentColors = []
        workspace.scheduleState = ScheduleEngine.State()
        workspace.sceneRevisions = []
        workspace.sceneDrafts = [:]
        workspace.lastDeletedRoom = nil
        workspace.lastDeletedScene = nil
        workspace.lastSceneResult = nil
        workspace.lastActionSummary = nil
        workspace.rehearsalSnapshot = []
        workspace.rehearsalSceneID = nil
        workspace.lookPreview = nil
        workspace.commandState = CommandCoordinator.State()
        workspace.discoveryChanges = []
        workspace.newlyDiscoveredIDs = []
        workspace.activeEffects = [:]
        workspace.liveShows = []
        workspace.napPhase = .inactive
        workspace.napSnapshotBrightness = [:]
        workspace.undoStack = []
        workspace.redoStack = []
        workspace.canUndo = false
        workspace.canRedo = false
        workspace.lastChangeTime = [:]
        workspace.razerActiveIDs = []
        workspace.scanStartingIDs = []
        workspace.scanStartingAddresses = [:]
        workspace.isScanning = false
        workspace.scanPhase = "Demo workspace"
        workspace.lastScanDate = nil
        workspace.scanResponseCount = 0
        workspace.statusMessage = "Demo workspace is active"
        workspace.commandError = Self.entryNotice
        workspace.commandErrorUndo = nil

        for device in workspace.devices where !device.isStale {
            let hex = LightManager.hexString(device.color)
            workspace.commandState.confirmedStates[device.id] = ConfirmedDeviceState(
                isOn: device.isOn,
                brightness: device.brightness,
                colorHex: hex,
                kelvin: device.kelvin,
                nanoleafAppearance: device.nanoleafAppearance,
                confirmedAt: timestamp
            )
            workspace.commandState.commandStates[device.id] = DeviceCommandState(
                lifecycle: .confirmed,
                summary: "Confirmed",
                updatedAt: timestamp
            )
        }

        return workspace
    }
}
