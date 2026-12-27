import XCTest
@testable import LumenDesk

/// Restoring a backup and getting a deleted room or Look back.
/// (LD-26, LD-27)
@MainActor
final class RecoveryTests: XCTestCase {
    private let level = DeviceSnapshot(isOn: true, brightness: 0.4, hue: 0.1, saturation: 0.8)

    // MARK: LD-26

    private func backup(from rig: LightRig) throws -> Data { try XCTUnwrap(rig.manager.exportConfigurationData()) }

    func testAGoodBackupSaysWhatItHoldsBeforeAndAfter() async throws {
        let source = LightRig()
        let lamp = try await source.addLIFX("Lamp"), away = try await source.addLIFX("Away")
        try source.room("Bedroom", [lamp, away])
        source.manager.saveComposedLook(name: "Evening", snapshots: [lamp.id: level])
        let data = try backup(from: source)

        let rig = LightRig()
        try await rig.addLIFX("Lamp")
        rig.manager.requestConfigurationImport(data, fileName: "Home.json")
        let ready = try XCTUnwrap(rig.manager.importReport)
        XCTAssertEqual(ready.outcome, .ready)
        XCTAssertEqual([ready.rooms, ready.looks, ready.matchedLights, ready.missingLights], [1, 1, 1, 1])
        XCTAssertTrue(rig.manager.rooms.isEmpty, "Nothing replaced until it is confirmed")

        rig.manager.confirmationCoordinator.confirmPendingRequest()
        XCTAssertEqual(rig.manager.importReport?.outcome, .restored)
        XCTAssertEqual(rig.manager.importReport?.detail,
                       "1 room, 1 Look. 1 of 2 saved lights known here; 1 not found yet, and kept in their rooms.")
        XCTAssertEqual(rig.relaunched().manager.rooms.map(\.name), ["Bedroom"])
    }

    func testABadOldOrRefusedBackupChangesNothingAndTheResultStays() async throws {
        let source = LightRig()
        let lamp = try await source.addLIFX("Lamp")
        try source.room("Bedroom", [lamp])
        let good = try backup(from: source)
        var newer = try XCTUnwrap(JSONSerialization.jsonObject(with: good) as? [String: Any])
        newer["schemaVersion"] = 999

        let rig = LightRig()
        try rig.room("Mine", [])
        func check(_ data: Data, _ expected: ConfigurationImportReport.Outcome, line: UInt = #line) {
            rig.manager.requestConfigurationImport(data, fileName: "Home.json")
            XCTAssertEqual(rig.manager.importReport?.outcome, expected, line: line)
            XCTAssertNil(rig.manager.confirmationCoordinator.pendingRequest, "Refused before asking", line: line)
            XCTAssertEqual(rig.manager.rooms.map(\.name), ["Mine"], line: line)
        }
        check(Data("not json".utf8), .unreadable)
        check(try JSONSerialization.data(withJSONObject: newer), .newerVersion(999))

        rig.manager.requestConfigurationImport(good, fileName: "Home.json")
        rig.manager.confirmationCoordinator.cancelPendingRequest()
        XCTAssertEqual(rig.manager.importReport?.outcome, .cancelled)
        XCTAssertEqual(rig.manager.rooms.map(\.name), ["Mine"])

        rig.store.isFull = true
        rig.manager.requestConfigurationImport(good, fileName: "Home.json")
        rig.manager.confirmationCoordinator.confirmPendingRequest()
        guard case .notSaved? = rig.manager.importReport?.outcome else { return XCTFail("\(String(describing: rig.manager.importReport))") }
        XCTAssertEqual(rig.manager.rooms.map(\.name), ["Mine"])
        XCTAssertEqual(rig.store.reopened().load().rooms.map(\.name), ["Mine"])
    }

    func testAConfirmationShowsOnTheSheetInFront() {
        let coordinator = ConfirmationCoordinator { .cautious }
        let root = UUID(), sheet = UUID(), settings = UUID()
        coordinator.registerPresenter(root, in: .main)
        coordinator.registerPresenter(settings, in: .settings)
        XCTAssertTrue(coordinator.isFrontmostPresenter(root))
        coordinator.registerPresenter(sheet, in: .main)
        XCTAssertFalse(coordinator.isFrontmostPresenter(root), "The view behind a sheet can't show an alert")
        XCTAssertTrue(coordinator.isFrontmostPresenter(sheet))
        XCTAssertTrue(coordinator.isFrontmostPresenter(settings), "Another window has its own front")
        coordinator.unregisterPresenter(sheet)
        XCTAssertTrue(coordinator.isFrontmostPresenter(root))
    }

    // MARK: LD-27

    func testDeletingARoomAlwaysAsksAndNamesItsLights() async throws {
        for policy in ConfirmationPolicy.allCases {
            let rig = LightRig()
            rig.defaults.set(policy.rawValue, forKey: AppPreferenceKey.confirmationPolicy)
            let lamp = try await rig.addLIFX("Lamp"), bedside = try await rig.addLIFX("Bedside")
            let room = try rig.room("Bedroom", [lamp, bedside])
            rig.manager.deleteRoom(room.id)
            let request = try XCTUnwrap(rig.manager.confirmationCoordinator.pendingRequest, "\(policy)")
            XCTAssertTrue(request.isDestructive)
            XCTAssertTrue(request.message.contains("Lamp") && request.message.contains("Bedside"), request.message)
            XCTAssertEqual(rig.manager.rooms.count, 1)
            rig.manager.confirmationCoordinator.cancelPendingRequest()
            XCTAssertEqual(rig.manager.rooms.count, 1)
        }
    }

    func testADeletedRoomComesBackAfterRelaunchWithItsLightsAndPlaces() async throws {
        let rig = LightRig()
        let lamp = try await rig.addLIFX("Lamp"), bedside = try await rig.addLIFX("Bedside")
        let room = try rig.room("Bedroom", [lamp, bedside])
        try rig.room("Hallway", [])
        rig.manager.setPlanAnchor(PlanAnchor(x: 0.2, y: 0.8), for: bedside.id, in: room.id)
        rig.manager.deleteRoom(room.id)
        rig.manager.confirmationCoordinator.confirmPendingRequest()
        XCTAssertEqual(rig.manager.rooms.map(\.name), ["Hallway"])

        let next = rig.relaunched().manager
        let item = try XCTUnwrap(next.recentlyDeleted.first)
        XCTAssertEqual(item.name, "Bedroom")
        // One of its lights has a new home by now, and keeps it.
        let hallway = try XCTUnwrap(next.rooms.first)
        next.assign(lightID: lamp.id, toRoom: hallway.id)
        next.restoreDeleted(item)
        XCTAssertEqual(next.rooms.map(\.name), ["Bedroom", "Hallway"], "Back where it stood in the list")
        XCTAssertEqual(next.rooms[0].id, room.id)
        XCTAssertEqual(next.rooms[0].lightIDs, [bedside.id])
        XCTAssertEqual(next.rooms[0].anchor(for: bedside.id), PlanAnchor(x: 0.2, y: 0.8))
        XCTAssertEqual(next.rooms[1].lightIDs, [lamp.id])
        XCTAssertTrue(next.recentlyDeleted.isEmpty)
    }

    func testADeletedLookCanBePutBackAndAFailedDeleteDeletesNothing() async throws {
        let rig = LightRig()
        let lamp = try await rig.addLIFX("Lamp")
        let look = try XCTUnwrap(rig.manager.saveComposedLook(name: "Evening", snapshots: [lamp.id: level]))
        rig.store.isFull = true
        rig.manager.deleteScene(look.id)
        rig.manager.confirmationCoordinator.confirmPendingRequest()
        XCTAssertEqual(rig.manager.scenes, [look])

        rig.store.isFull = false
        rig.manager.deleteScene(look.id)
        rig.manager.confirmationCoordinator.confirmPendingRequest()
        XCTAssertTrue(rig.manager.scenes.isEmpty)
        let next = rig.relaunched().manager
        next.restoreDeleted(try XCTUnwrap(next.recentlyDeleted.first))
        XCTAssertEqual(next.scenes.map(\.name), ["Evening"])
        XCTAssertEqual(next.scenes.first?.snapshots, look.snapshots)
    }

    func testAnEarlierVersionOfALookCanBeReachedAndRestored() async throws {
        let rig = LightRig()
        let lamp = try await rig.addLIFX("Lamp")
        let look = try XCTUnwrap(rig.manager.saveComposedLook(name: "Evening", snapshots: [lamp.id: level]))
        var brighter = level
        brighter.brightness = 0.9
        rig.manager.saveComposedLook(name: "Evening", snapshots: [lamp.id: brighter], replacing: look.id)
        XCTAssertEqual(rig.manager.lastActionSummary?.contains("Previous versions"), true)

        let next = rig.relaunched().manager
        let revision = try XCTUnwrap(next.revisions(for: look.id).first)
        XCTAssertEqual(revision.snapshots[lamp.id]?.brightness ?? 0, 0.4, accuracy: 0.001)
        XCTAssertTrue(next.restoreSceneRevision(revision))
        XCTAssertEqual(next.scenes.first?.snapshots[lamp.id]?.brightness ?? 0, 0.4, accuracy: 0.001)
        XCTAssertEqual(next.revisions(for: look.id).count, 2, "Going back keeps the version left behind")
    }
}
