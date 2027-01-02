import XCTest
import Combine
import SwiftUI
#if os(macOS)
import AppKit
#endif
@testable import LumenDesk

// MARK: - Name parsing

final class RoomNameParserTests: XCTestCase {

    func testReadsTheRoomOutOfCommonVendorNames() {
        let cases: [(name: String, room: String, token: String)] = [
            ("Kitchen Counter L", "Kitchen", "kitchen"),
            ("Bed Left", "Bedroom", "bed"),
            ("TV Backlight", "Living Room", "tv"),
            ("Monitor Light Bar", "Office", "monitor"),
            ("Back Porch", "Outdoor", "porch"),
            ("Hallway Downlight", "Hallway", "hall")
        ]
        for expected in cases {
            let candidate = RoomNameParser.candidate(for: expected.name)
            XCTAssertEqual(candidate?.room, expected.room, "room for \(expected.name)")
            XCTAssertEqual(candidate?.token, expected.token, "token for \(expected.name)")
        }
    }

    func testNamesWithNoRoomInThemReturnNothing() {
        for name in ["LIFX Bulb 3", "Govee H619A", "Strip 2", "", "   "] {
            XCTAssertNil(RoomNameParser.candidate(for: name), "expected no candidate for \(name)")
        }
    }

    /// A three-letter-or-longer token may match the start of a longer word, so
    /// "bed" catches "bedroom". Shorter tokens must not, or a model number
    /// containing those letters starts inventing rooms.
    func testShortTokensNeverMatchInsideAWord() {
        XCTAssertEqual(RoomNameParser.candidate(for: "Bedroom Lamp")?.room, "Bedroom")
        XCTAssertEqual(RoomNameParser.candidate(for: "Bathroom Mirror")?.room, "Bathroom")

        // "tv" is two characters, so it only matches as a whole word.
        XCTAssertNil(RoomNameParser.candidate(for: "H6TVX Strip"))
        XCTAssertEqual(RoomNameParser.candidate(for: "TV Backlight")?.token, "tv")
    }

    func testPunctuationAndCaseAreNormalised() {
        XCTAssertEqual(RoomNameParser.normalize("Kitchen-Counter_L"), "kitchen counter l")
        XCTAssertEqual(RoomNameParser.candidate(for: "KITCHEN--COUNTER")?.room, "Kitchen")
        XCTAssertEqual(RoomNameParser.candidate(for: "kitchen.counter.left")?.room, "Kitchen")
    }

    func testMultiWordTokensMatchAsAPhrase() {
        XCTAssertEqual(RoomNameParser.candidate(for: "Key Light")?.room, "Office")
        XCTAssertEqual(RoomNameParser.candidate(for: "Key Light")?.token, "key light")
    }

    /// The whole point of the parser is that a wrong guess costs one tap and a
    /// missing guess costs a whole flash cycle, so it should catch the bulk of
    /// a realistic rig.
    func testGroupsARealisticRigAndLeavesTheRestForTheFlashLoop() {
        let rig: [(id: String, name: String)] = [
            ("01", "TV Backlight"),
            ("02", "LIFX Bulb 3"),
            ("03", "Shelf Strip"),
            ("04", "Kitchen Counter L"),
            ("05", "Kitchen Counter R"),
            ("06", "Pendant"),
            ("07", "Bed Left"),
            ("08", "Bed Right"),
            ("09", "Closet"),
            ("10", "Key Light"),
            ("11", "Monitor Light Bar")
        ]

        let proposals = RoomNameParser.proposals(for: rig)
        let names = proposals.map(\.name)

        XCTAssertEqual(Set(names), ["Kitchen", "Bedroom", "Office"])
        XCTAssertEqual(proposals.first(where: { $0.name == "Kitchen" })?.lightIDs, ["04", "05"])
        XCTAssertEqual(proposals.first(where: { $0.name == "Bedroom" })?.lightIDs, ["07", "08"])
        XCTAssertEqual(proposals.first(where: { $0.name == "Office" })?.lightIDs, ["10", "11"])

        // "TV Backlight" matches Living Room on its own, which is exactly the
        // room-of-one case: a single fixture is not evidence a room exists.
        XCTAssertFalse(names.contains("Living Room"))

        let sorted = proposals.flatMap(\.lightIDs)
        XCTAssertEqual(sorted.count, 6, "six of eleven sort themselves; the rest go to the flash loop")
    }

    func testRoomOfOneIsDiscardedButTheThresholdIsAdjustable() {
        let single: [(id: String, name: String)] = [("01", "Kitchen Island")]
        XCTAssertTrue(RoomNameParser.proposals(for: single).isEmpty)
        XCTAssertEqual(RoomNameParser.proposals(for: single, minimumMembers: 1).count, 1)
    }

    /// Proposal order must come from the input, never from Dictionary
    /// iteration, or the setup screen reshuffles itself between launches.
    func testProposalOrderFollowsFirstAppearance() {
        let rig: [(id: String, name: String)] = [
            ("01", "Bed Left"), ("02", "Bed Right"),
            ("03", "Kitchen Counter L"), ("04", "Kitchen Counter R")
        ]
        XCTAssertEqual(RoomNameParser.proposals(for: rig).map(\.name), ["Bedroom", "Kitchen"])
    }
}

// MARK: - Fixture symbols

final class FixtureSymbolTests: XCTestCase {

    /// A Luna is both a matrix and segmented; the square is the more specific
    /// statement, so it has to win.
    func testMatrixBeatsSegments() {
        XCTAssertEqual(FixtureSymbol.classify(isMatrix: true, hasSegments: true), .panel)
        XCTAssertEqual(FixtureSymbol.classify(isMatrix: true, hasSegments: false), .panel)
    }

    func testSegmentedFixturesAreStrips() {
        XCTAssertEqual(FixtureSymbol.classify(isMatrix: false, hasSegments: true), .strip)
    }

    /// A fixture the catalog has never seen still has to land somewhere.
    func testAnythingElseIsABulb() {
        XCTAssertEqual(FixtureSymbol.classify(isMatrix: false, hasSegments: false), .bulb)
    }
}

// MARK: - Board layout

final class PlanLayoutTests: XCTestCase {

    private func room(_ count: Int) -> (id: UUID, fixtureCount: Int) {
        (id: UUID(), fixtureCount: count)
    }

    func testFootprintGrowsWithFixtureCount() {
        XCTAssertEqual(PlanLayout.defaultSpan(fixtureCount: 0).width, 1)
        XCTAssertEqual(PlanLayout.defaultSpan(fixtureCount: 1).width, 1)
        XCTAssertEqual(PlanLayout.defaultSpan(fixtureCount: 1).height, 1)
        XCTAssertEqual(PlanLayout.defaultSpan(fixtureCount: 3).width, 2)
        XCTAssertEqual(PlanLayout.defaultSpan(fixtureCount: 3).height, 1)
        XCTAssertEqual(PlanLayout.defaultSpan(fixtureCount: 4).height, 2)
        XCTAssertEqual(PlanLayout.defaultSpan(fixtureCount: 7).width, 3)
    }

    func testAutoArrangePlacesEveryRoomWithoutOverlapAndInsideTheBoard() {
        let rooms = [room(3), room(3), room(2), room(2), room(1), room(6), room(1)]
        let frames = PlanLayout.autoArrange(rooms)

        XCTAssertEqual(frames.count, rooms.count, "every room gets a frame")

        for (id, frame) in frames {
            XCTAssertGreaterThanOrEqual(frame.column, 0)
            XCTAssertGreaterThanOrEqual(frame.row, 0)
            XCTAssertLessThanOrEqual(frame.maxColumn, PlanLayout.columns,
                                     "no block may hang off the right edge")
            for (otherID, other) in frames where otherID != id {
                XCTAssertFalse(frame.intersects(other), "\(frame) overlaps \(other)")
            }
        }
    }

    /// A plan that rearranges itself between launches is a plan you have to
    /// re-learn, which would defeat the entire direction.
    func testAutoArrangeIsDeterministic() {
        let rooms = [room(4), room(2), room(1), room(3), room(2)]
        XCTAssertEqual(PlanLayout.autoArrange(rooms), PlanLayout.autoArrange(rooms))
    }

    func testAutoArrangePutsTheBiggestRoomFirst() {
        let small = room(1)
        let big = room(8)
        let frames = PlanLayout.autoArrange([small, big])
        XCTAssertEqual(frames[big.id], RoomPlanFrame(column: 0, row: 0, width: 3, height: 2))
        XCTAssertNotEqual(frames[small.id]?.column, 0, "the one-lamp room yields the origin")
    }

    func testAutoArrangeHandlesAnEmptyHome() {
        XCTAssertTrue(PlanLayout.autoArrange([]).isEmpty)
        XCTAssertEqual(PlanLayout.rowCount(for: [:]), PlanLayout.minimumRows)
    }

    func testCanPlaceRefusesOverlapsAndOutOfBounds() {
        let a = UUID(), b = UUID()
        let frames: [UUID: RoomPlanFrame] = [
            a: RoomPlanFrame(column: 0, row: 0, width: 2, height: 2),
            b: RoomPlanFrame(column: 4, row: 0, width: 2, height: 1)
        ]

        // Straight onto another room.
        XCTAssertFalse(PlanLayout.canPlace(RoomPlanFrame(column: 1, row: 1), for: b, among: frames))
        // Off the right edge.
        XCTAssertFalse(PlanLayout.canPlace(RoomPlanFrame(column: 5, row: 3, width: 2, height: 1),
                                           for: b, among: frames))
        // Negative origin.
        XCTAssertFalse(PlanLayout.canPlace(RoomPlanFrame(column: -1, row: 0), for: b, among: frames))
        // Free space is fine.
        XCTAssertTrue(PlanLayout.canPlace(RoomPlanFrame(column: 2, row: 0, width: 2, height: 1),
                                          for: b, among: frames))
        // Rows are unbounded downward, so the board can always grow.
        XCTAssertTrue(PlanLayout.canPlace(RoomPlanFrame(column: 0, row: 40), for: b, among: frames))
    }

    /// A room must be allowed to occupy the cells it already occupies, or
    /// resizing by one cell would immediately refuse itself.
    func testCanPlaceIgnoresTheRoomsOwnCurrentFrame() {
        let a = UUID()
        let frames = [a: RoomPlanFrame(column: 1, row: 1, width: 2, height: 2)]
        XCTAssertTrue(PlanLayout.canPlace(RoomPlanFrame(column: 1, row: 1, width: 3, height: 2),
                                          for: a, among: frames))
    }

    func testRowCountCoversTheLowestBlockButNeverGoesBelowTheMinimum() {
        let a = UUID()
        XCTAssertEqual(PlanLayout.rowCount(for: [a: RoomPlanFrame(column: 0, row: 0)]),
                       PlanLayout.minimumRows)
        XCTAssertEqual(PlanLayout.rowCount(for: [a: RoomPlanFrame(column: 0, row: 6, height: 2)]), 8)
    }

    func testFrameIntersectionIsEdgeExclusive() {
        let a = RoomPlanFrame(column: 0, row: 0, width: 2, height: 2)
        XCTAssertFalse(a.intersects(RoomPlanFrame(column: 2, row: 0, width: 2, height: 2)),
                       "blocks that share an edge do not overlap")
        XCTAssertFalse(a.intersects(RoomPlanFrame(column: 0, row: 2, width: 2, height: 2)))
        XCTAssertTrue(a.intersects(RoomPlanFrame(column: 1, row: 1, width: 2, height: 2)))
    }

    func testDefaultAnchorsSpreadFixturesAndStayInsideTheBlock() {
        XCTAssertTrue(PlanLayout.defaultAnchors(count: 0).isEmpty)

        let anchors = PlanLayout.defaultAnchors(count: 5)
        XCTAssertEqual(anchors.count, 5)
        for anchor in anchors {
            XCTAssertGreaterThanOrEqual(anchor.x, 0.06)
            XCTAssertLessThanOrEqual(anchor.x, 0.94)
            XCTAssertGreaterThanOrEqual(anchor.y, 0.06)
            XCTAssertLessThanOrEqual(anchor.y, 0.94)
        }
        XCTAssertEqual(anchors.map(\.x), anchors.map(\.x).sorted(), "fixtures run left to right")
        XCTAssertNotEqual(anchors[0].y, anchors[1].y, "neighbours sit in different depth bands")
    }

    func testAnchorsClampRatherThanEscapeTheBlock() {
        let anchor = PlanAnchor(x: -3, y: 9)
        XCTAssertEqual(anchor.x, 0.06, accuracy: 0.0001)
        XCTAssertEqual(anchor.y, 0.94, accuracy: 0.0001)
    }
}

final class RoomCommissioningProgressTests: XCTestCase {
    func testFindCanContinueWhenDiscoveryReturnsNoFixtures() {
        XCTAssertTrue(RoomCommissioningProgress.canContinueFromFind(
            selectedCount: 0,
            discoveredCount: 0
        ))
    }

    func testFindStillRequiresASelectionWhenFixturesWereDiscovered() {
        XCTAssertFalse(RoomCommissioningProgress.canContinueFromFind(
            selectedCount: 0,
            discoveredCount: 3
        ))
        XCTAssertTrue(RoomCommissioningProgress.canContinueFromFind(
            selectedCount: 1,
            discoveredCount: 3
        ))
    }
}

final class RoomWorkspaceTests: XCTestCase {
    @MainActor
    func testRoomCanvasSessionKeepsSelectionInsideTheOpenRoom() {
        let roomA = Room(name: "A", lightIDs: ["a", "b"])
        let roomB = Room(name: "B", lightIDs: ["c"])
        let devices = [
            LightDevice(id: "a", brand: .lifx, backendID: "a", name: "A", address: "test"),
            LightDevice(id: "b", brand: .govee, backendID: "b", name: "B", address: "test"),
            LightDevice(id: "c", brand: .lifx, backendID: "c", name: "C", address: "test")
        ]
        let session = RoomCanvasSessionStore()

        session.reconcile(rooms: [roomA, roomB], devices: devices)
        XCTAssertEqual(session.selectedRoomID, roomA.id)
        XCTAssertEqual(session.selectedFixtureIDs, ["a", "b"])

        session.select(roomB, devices: [devices[2]])
        XCTAssertEqual(session.selectedFixtureIDs, ["c"])
        session.reconcile(rooms: [roomA], devices: Array(devices.prefix(2)))
        XCTAssertEqual(session.selectedRoomID, roomA.id)
        XCTAssertEqual(session.selectedFixtureIDs, ["a", "b"])

        XCTAssertTrue(session.select(roomID: roomB.id, rooms: [roomA, roomB], devices: devices))
        XCTAssertEqual(session.selectedRoomID, roomB.id)
        XCTAssertEqual(session.selectedFixtureIDs, ["c"])
    }

    @MainActor
    func testRoomCanvasSessionDoesNotExpandAStaleSelection() {
        let room = Room(name: "Room", lightIDs: ["a", "b"])
        let a = LightDevice(id: "a", brand: .lifx, backendID: "a", name: "A", address: "test")
        let b = LightDevice(id: "b", brand: .govee, backendID: "b", name: "B", address: "test")
        let session = RoomCanvasSessionStore()

        session.select(room, devices: [a, b])
        session.selectedFixtureIDs = ["a"]
        let afterMove = Room(id: room.id, name: room.name, lightIDs: ["b"])
        session.reconcile(rooms: [afterMove], devices: [b])

        XCTAssertEqual(session.selectedFixtureIDs, ["a"],
                       "a removed fixture remains as an empty-target sentinel")
        XCTAssertTrue(session.selectedFixtureIDs.intersection(afterMove.lightIDs).isEmpty)
    }

    @MainActor
    func testRoomAggregateObservesIndividualDevicesAndIncludesStaleTargets() throws {
        let manager = LightManager(defaults: UserDefaults(suiteName: UUID().uuidString)!,
                                   persistenceStore: temporaryPersistenceStore())
        manager.enterDemoMode()
        defer { manager.exitDemoMode() }
        let a = try XCTUnwrap(manager.devices.first)
        let b = try XCTUnwrap(manager.devices.last)
        a.brightness = 0.2
        b.brightness = 0.6
        a.kelvin = 2_700
        b.kelvin = 5_000
        b.isStale = true
        XCTAssertEqual(RoomOutputState.level(of: [a, b]), 0.4, accuracy: 0.001)
        XCTAssertEqual(RoomOutputState.kelvin(of: [a, b]), 3_850, accuracy: 0.001)
        XCTAssertTrue(RoomOutputState.hasMixedBrightness([a, b]))
        XCTAssertTrue(RoomOutputState.hasMixedKelvin([a, b]))
        b.brightness = a.brightness
        b.kelvin = a.kelvin
        XCTAssertFalse(RoomOutputState.hasMixedBrightness([a, b]))
        XCTAssertFalse(RoomOutputState.hasMixedKelvin([a, b]))
        b.brightness = 0.6
        b.kelvin = 5_000
        let aggregate = RoomOutputState(lights: [a, b])
        var updates = 0
        let token = aggregate.objectWillChange.sink { updates += 1 }
        defer { token.cancel() }
        a.brightness = 0.8
        XCTAssertGreaterThan(updates, 0, "Device updates must invalidate the room readout")
        XCTAssertEqual(RoomOutputState.level(of: [a, b]), 0.7, accuracy: 0.001)
        // A narrower selection gets its own observer (the call sites key the
        // view's identity on its targets), and it never hears other lights.
        let narrowed = RoomOutputState(lights: [b])
        var narrowedUpdates = 0
        let narrowedToken = narrowed.objectWillChange.sink { narrowedUpdates += 1 }
        defer { narrowedToken.cancel() }
        a.brightness = 0.1
        XCTAssertEqual(narrowedUpdates, 0, "A target set must not observe lights outside it")
        b.brightness = 0.5
        XCTAssertGreaterThan(narrowedUpdates, 0)
        manager.setPower(deviceIDs: [a.id, b.id], on: true)
        XCTAssertTrue(b.isOn, "Stale lights remain eligible for a recovery command")
    }

    @MainActor
    func testObservedFixtureChangeIsVisibleUntilAcknowledged() async throws {
        let manager = LightManager(defaults: UserDefaults(suiteName: UUID().uuidString)!,
                                   persistenceStore: temporaryPersistenceStore())
        manager.lifxDiscovered(macHex: "001122334455", address: "192.0.2.10")
        try await Task.sleep(nanoseconds: 20_000_000)
        let device = try XCTUnwrap(manager.devices.first)

        manager.lifxDidUpdate(
            macHex: "001122334455",
            label: "Desk",
            color: LIFXHSBK(hue: 0, saturation: 0, brightness: 20_000, kelvin: 3_500),
            isOn: true
        )
        try await Task.sleep(nanoseconds: 20_000_000)
        XCTAssertFalse(manager.externallyChangedDeviceIDs.contains(device.id))

        manager.lifxDidUpdate(
            macHex: "001122334455",
            label: "Desk",
            color: LIFXHSBK(hue: 30_000, saturation: 50_000, brightness: 45_000, kelvin: 4_200),
            isOn: true
        )
        try await Task.sleep(nanoseconds: 20_000_000)
        XCTAssertTrue(manager.externallyChangedDeviceIDs.contains(device.id))
        XCTAssertEqual(RoomCanvasStatus.resolve([device], manager: manager), .changedElsewhere)

        manager.acknowledgeExternalChange(deviceIDs: [device.id])
        XCTAssertFalse(manager.externallyChangedDeviceIDs.contains(device.id))
    }

    @MainActor
    func testLookCaptureAndScopedRecallRestoreTheSavedFixtureState() throws {
        let manager = LightManager(defaults: UserDefaults(suiteName: UUID().uuidString)!,
                                   persistenceStore: temporaryPersistenceStore())
        manager.enterDemoMode()
        defer { manager.exitDemoMode() }
        let room = try XCTUnwrap(manager.rooms.first)
        let target = try XCTUnwrap(manager.devices(in: room).first {
            !$0.isStale && $0.brand == .lifx && !$0.isLIFXLuna
        })
        target.isOn = true
        target.brightness = 0.37
        target.color = Color(red: 0.92, green: 0.24, blue: 0.12)
        let savedColor = target.color.lifxReportedEquivalent
        let look = try XCTUnwrap(manager.captureLook(name: "Ember", deviceIDs: [target.id]))

        target.isOn = false
        target.brightness = 0.91
        target.color = .blue
        manager.applyLook(look, deviceIDs: [target.id])

        XCTAssertTrue(target.isOn)
        XCTAssertEqual(target.brightness, 0.37, accuracy: 0.001)
        XCTAssertEqual(target.color.rgbDistance(to: savedColor), 0, accuracy: 0.001)
        XCTAssertEqual(manager.scenes.last?.name, "Ember")
    }

    @MainActor
    func testRoomPowerAndBrightnessTakeOverShowsAndRestoreOtherLights() throws {
        let manager = LightManager(defaults: UserDefaults(suiteName: UUID().uuidString)!,
                                   persistenceStore: temporaryPersistenceStore())
        manager.enterDemoMode()
        defer { manager.exitDemoMode() }
        let a = try XCTUnwrap(manager.devices.first { !$0.isStale })
        let b = try XCTUnwrap(manager.devices.last { !$0.isStale && $0.id != a.id })
        a.isOn = true
        b.brightness = 0.31
        var config = MusicModeConfiguration.configuration(for: .balanced)
        config.usesSyntheticDemoPattern = true
        manager.startMusicMode(configuration: config, scope: .all)
        XCTAssertEqual(manager.activeEffects[.all], "music-pulse")
        manager.setPower(deviceIDs: [a.id], on: false)
        manager.musicModeController.renderNowForTesting()
        XCTAssertNil(manager.activeEffects[.all])
        XCTAssertFalse(a.isOn)
        XCTAssertEqual(b.brightness, 0.31, accuracy: 0.001)
        manager.startMusicMode(configuration: config, scope: .all)
        manager.setBrightness(deviceIDs: [a.id], value: 1.4)
        manager.musicModeController.renderNowForTesting()
        XCTAssertNil(manager.activeEffects[.all])
        XCTAssertEqual(a.brightness, 1)
        XCTAssertEqual(b.brightness, 0.31, accuracy: 0.001)
        let room = try XCTUnwrap(manager.rooms.first { $0.lightIDs.contains(a.id) })
        manager.startMusicMode(configuration: config, scope: .all)
        manager.setBrightness(in: room, value: 0.42)
        XCTAssertNil(manager.activeEffects[.all])
        XCTAssertEqual(a.brightness, 0.42, accuracy: 0.001)
        manager.startMusicMode(configuration: config, scope: .all)
        manager.setPower(in: room, on: false)
        manager.confirmationCoordinator.confirmPendingRequest()
        XCTAssertNil(manager.activeEffects[.all])
        XCTAssertFalse(a.isOn)
        manager.startMusicMode(configuration: config, scope: .all)
        manager.setAllBrightness(0.25)
        XCTAssertTrue(manager.activeEffects.isEmpty)
        manager.startMusicMode(configuration: config, scope: .all)
        manager.setAllPower(on: false)
        manager.confirmationCoordinator.confirmPendingRequest()
        XCTAssertTrue(manager.activeEffects.isEmpty)
        XCTAssertTrue(manager.devices.allSatisfy { !$0.isOn })
    }

    @MainActor
    func testSelectedColorSchemeCannotReachUnselectedLightsOrAnotherRoom() throws {
        let manager = LightManager(defaults: UserDefaults(suiteName: UUID().uuidString)!,
                                   persistenceStore: temporaryPersistenceStore())
        manager.enterDemoMode()
        defer { manager.exitDemoMode() }
        let room = try XCTUnwrap(manager.rooms.first { manager.devices(in: $0).count >= 2 })
        let a = try XCTUnwrap(manager.devices(in: room).first)
        let b = try XCTUnwrap(manager.devices(in: room).last)
        let outside = try XCTUnwrap(manager.devices.dropFirst().first)
        manager.createRoom(name: "Outside")
        let outsideRoom = try XCTUnwrap(manager.rooms.first { $0.name == "Outside" })
        manager.assign(lightID: outside.id, toRoom: outsideRoom.id)
        b.isOn = false
        outside.isOn = false
        let before = b.color
        manager.applyTheme(try XCTUnwrap(LightingCatalog.themes.first),
                           deviceIDs: [a.id, outside.id], in: .room(room.id))
        XCTAssertTrue(a.isOn)
        XCTAssertFalse(b.isOn)
        XCTAssertFalse(outside.isOn)
        XCTAssertEqual(b.color, before)
        manager.undo()
        XCTAssertFalse(outside.isOn)
    }

    @MainActor
    func testLookPreviewUsesPersistedRoomOrderInsteadOfDiscoveryOrder() throws {
        let manager = LightManager(defaults: UserDefaults(suiteName: UUID().uuidString)!,
                                   persistenceStore: temporaryPersistenceStore())
        manager.enterDemoMode()
        defer { manager.exitDemoMode() }
        let initialRoom = try XCTUnwrap(manager.rooms.first)
        let initialTargets = manager.devices(in: initialRoom)
        let candidate = try XCTUnwrap(initialTargets.dropFirst().first { device in
            guard !device.isStale else { return false }
            if case .solid = manager.themeCapability(for: device) { return true }
            return false
        })
        let initialIndex = try XCTUnwrap(initialRoom.lightIDs.firstIndex(of: candidate.id))
        for _ in 0..<initialIndex {
            manager.moveLight(candidate.id, in: initialRoom.id, by: -1)
        }

        let reorderedRoom = try XCTUnwrap(manager.rooms.first { $0.id == initialRoom.id })
        let orderedTargets = manager.devices(in: reorderedRoom)
        XCTAssertEqual(orderedTargets.first?.id, candidate.id)
        let theme = try XCTUnwrap(LightingCatalog.theme(withID: "sapphire-hour"))
        let fixtures = orderedTargets.map {
            ThemeFixture(id: $0.id, capability: manager.themeCapability(for: $0), kelvin: $0.kelvin)
        }
        let expected = try XCTUnwrap(
            ThemePlanner.plan(theme, fixtures: fixtures).fixtures.first { $0.fixtureID == candidate.id }
        )

        manager.startLookPreview(
            theme,
            deviceIDs: Set(reorderedRoom.lightIDs),
            in: .room(reorderedRoom.id),
            transitionDuration: 0
        )
        defer { manager.stopSceneRehearsal(restore: true) }

        XCTAssertLessThan(candidate.color.rgbDistance(to: expected.tone.displayColor), 0.001)
        XCTAssertEqual(candidate.brightness, expected.brightness, accuracy: 0.001)
    }

    @MainActor
    func testLiveBrushUpdatesPreserveTheOpeningSpatialStateAndPreviewIdentity() throws {
        let manager = LightManager(defaults: UserDefaults(suiteName: UUID().uuidString)!,
                                   persistenceStore: temporaryPersistenceStore())
        manager.enterDemoMode()
        defer { manager.exitDemoMode() }
        let room = try XCTUnwrap(manager.rooms.first)
        let targets = manager.devices(in: room)
        let ids = Set(targets.map(\.id))
        let strip = try XCTUnwrap(targets.first { manager.segmentProfile(for: $0)?.layout == .cobStrip })
        let luna = try XCTUnwrap(targets.first { $0.isLIFXLuna })
        manager.applySegments(strip, state: manager.segmentState(for: strip))
        let originalSegments = manager.activeSegmentState(for: strip.id)
        let originalMatrix = manager.activeLIFXMatrixState(for: luna.id)
        let originalPower = Dictionary(uniqueKeysWithValues: targets.map { ($0.id, $0.isOn) })
        let originalBrightness = Dictionary(uniqueKeysWithValues: targets.map { ($0.id, $0.brightness) })
        let theme = try XCTUnwrap(LightingCatalog.theme(withID: "aurora"))

        let previewID = try XCTUnwrap(manager.startLookPreview(
            LookBrush.spatialWash.applying(to: theme), deviceIDs: ids, in: .room(room.id),
            transitionDuration: 0
        ))
        let washSegments = manager.activeSegmentState(for: strip.id)
        let washMatrix = manager.activeLIFXMatrixState(for: luna.id)
        XCTAssertEqual(manager.startLookPreview(
            LookBrush.gradient.applying(to: theme), deviceIDs: ids, in: .room(room.id),
            transitionDuration: 0, updating: previewID
        ), previewID)
        XCTAssertNotEqual(manager.activeSegmentState(for: strip.id)?.colors, washSegments?.colors)
        XCTAssertNotEqual(manager.activeLIFXMatrixState(for: luna.id)?.colors, washMatrix?.colors)

        manager.stopSceneRehearsal(restore: true)
        XCTAssertEqual(manager.activeSegmentState(for: strip.id), originalSegments)
        XCTAssertEqual(manager.activeLIFXMatrixState(for: luna.id), originalMatrix)
        for light in targets {
            XCTAssertEqual(light.isOn, originalPower[light.id])
            XCTAssertEqual(light.brightness, try XCTUnwrap(originalBrightness[light.id]), accuracy: 0.001)
        }
        // A coalesced edit that wakes after Restore cannot relight the room.
        XCTAssertNil(manager.startLookPreview(theme, deviceIDs: ids, in: .room(room.id), updating: previewID))
        XCTAssertNil(manager.rehearsalSceneID)
        XCTAssertEqual(manager.activeSegmentState(for: strip.id), originalSegments)
    }

    @MainActor
    func testLivePreviewScopeChangesRestoreExcludedLightsAndCaptureNewTargets() throws {
        let manager = LightManager(defaults: UserDefaults(suiteName: UUID().uuidString)!,
                                   persistenceStore: temporaryPersistenceStore())
        manager.enterDemoMode()
        defer { manager.exitDemoMode() }
        let room = try XCTUnwrap(manager.rooms.first)
        let bulbs = manager.devices(in: room).filter {
            if case .solid = manager.themeCapability(for: $0) { return true }
            return false
        }
        // One of these is the Sample Room's offline light, which a preview now
        // skips and reports. This test is about scope, so both answer.
        for bulb in bulbs { bulb.isStale = false }
        XCTAssertGreaterThanOrEqual(bulbs.count, 2)
        let a = try XCTUnwrap(bulbs.first)
        let b = try XCTUnwrap(bulbs.last)
        a.isOn = false
        a.color = .red
        a.brightness = 0.27
        b.color = .blue
        b.brightness = 0.43
        let theme = try XCTUnwrap(LightingCatalog.theme(withID: "afterglow"))
        let id = try XCTUnwrap(manager.startLookPreview(theme, deviceIDs: [a.id], in: .room(room.id)))

        manager.startLookPreview(theme, deviceIDs: [a.id, b.id], in: .room(room.id), updating: id)
        manager.startLookPreview(theme, deviceIDs: [b.id], in: .room(room.id), updating: id)
        XCTAssertFalse(a.isOn)
        XCTAssertEqual(a.brightness, 0.27, accuracy: 0.001)
        XCTAssertLessThan(a.color.rgbDistance(to: .red), 0.001)
        XCTAssertEqual(manager.rehearsalSceneID, id)

        manager.startLookPreview(theme, deviceIDs: [], in: .room(room.id), updating: id)
        XCTAssertNil(manager.rehearsalSceneID)
        XCTAssertEqual(b.brightness, 0.43, accuracy: 0.001)
        XCTAssertLessThan(b.color.rgbDistance(to: .blue), 0.001)
    }

    func testSelectionNeverExpandsAStaleSelectionToTheWholeRoom() {
        XCTAssertEqual(RoomTarget.lights(["gone"]).deviceIDs(in: ["a", "b"]), [])
        XCTAssertEqual(RoomTarget.lights(["a", "gone"]).deviceIDs(in: ["a", "b"]), ["a"])
        // The whole room is its own choice. An empty selection used to stand
        // in for it, which turned None into All.
        XCTAssertEqual(RoomTarget.wholeRoom.deviceIDs(in: ["a", "b"]), ["a", "b"])
        XCTAssertEqual(RoomTarget.lights([]).deviceIDs(in: ["a", "b"]), [])
    }

    func testSelectionDropsRemovedFixturesWithoutInventingMembers() {
        XCTAssertEqual(RoomWorkspaceSelection.reconciled(selected: ["a", "b"], available: ["b", "c"]), ["b"])
        // A selection whose fixtures all left (moved to another room, forgotten)
        // stays until cleared, so the next edit cannot widen to the whole room.
        let removed = RoomWorkspaceSelection.reconciled(selected: ["gone"], available: ["b", "c"])
        XCTAssertEqual(removed, ["gone"])
        XCTAssertEqual(RoomTarget.lights(removed).deviceIDs(in: ["b", "c"]), [])
    }

    func testInvertSelectsTheRestOfTheRoomAndDropsDepartedFixtures() {
        XCTAssertEqual(RoomWorkspaceSelection.inverted(selected: ["a"], available: ["a", "b", "c"]), ["b", "c"])
        XCTAssertEqual(RoomWorkspaceSelection.inverted(selected: [], available: ["a", "b"]), ["a", "b"])
        XCTAssertEqual(RoomWorkspaceSelection.inverted(selected: ["a", "b"], available: ["a", "b"]), [])
        // A fixture that left the room must not survive the invert as a hidden member.
        XCTAssertEqual(RoomWorkspaceSelection.inverted(selected: ["gone", "a"], available: ["a", "b"]), ["b"])
    }

    func testMarqueeCatchesFixturesItTouchesInAnyDragDirection() {
        let targets: [String: CGRect] = [
            "left": CGRect(x: 0, y: 0, width: 20, height: 20),
            "middle": CGRect(x: 50, y: 0, width: 20, height: 20),
            "right": CGRect(x: 100, y: 0, width: 20, height: 20)
        ]
        // Touching the edge of a target is enough; swallowing it is not needed.
        let box = CGRect(x: 15, y: 5, width: 40, height: 5)
        XCTAssertEqual(
            RoomWorkspaceSelection.marquee(box, targets: targets, base: ["right"], mode: .replace),
            ["left", "middle"]
        )
        // Dragging up and to the left gives a negative-sized box.
        let reversed = CGRect(x: 55, y: 10, width: -40, height: -5)
        XCTAssertEqual(
            RoomWorkspaceSelection.marquee(reversed, targets: targets, base: [], mode: .replace),
            ["left", "middle"]
        )
        XCTAssertEqual(
            RoomWorkspaceSelection.marquee(CGRect(x: 30, y: 40, width: 10, height: 10),
                                           targets: targets, base: ["left"], mode: .replace),
            []
        )
    }

    func testExtendingMarqueeAddsToTheSelectionHeldWhenTheDragBegan() {
        let targets: [String: CGRect] = [
            "a": CGRect(x: 0, y: 0, width: 10, height: 10),
            "b": CGRect(x: 40, y: 0, width: 10, height: 10)
        ]
        let box = CGRect(x: 35, y: 0, width: 10, height: 10)
        XCTAssertEqual(
            RoomWorkspaceSelection.marquee(box, targets: targets, base: ["a"], mode: .extend),
            ["a", "b"]
        )
        // Shrinking the box off a fixture releases it, but never the base.
        XCTAssertEqual(
            RoomWorkspaceSelection.marquee(CGRect(x: 200, y: 0, width: 1, height: 1),
                                           targets: targets, base: ["a"], mode: .extend),
            ["a"]
        )
    }

    @MainActor
    func testUndoCancelsPendingDebouncedBrightness() throws {
        let manager = LightManager(defaults: UserDefaults(suiteName: UUID().uuidString)!,
                                   persistenceStore: temporaryPersistenceStore())
        manager.enterDemoMode()
        defer { manager.exitDemoMode() }
        let device = try XCTUnwrap(manager.devices.first { !$0.isStale })
        let original = device.brightness
        manager.setBrightness(deviceIDs: [device.id], value: 0.42)
        XCTAssertEqual(device.brightness, 0.42, accuracy: 0.001)
        XCTAssertTrue(manager.pendingBrightnessDeviceIDsForTesting.contains(device.id))
        manager.undo()
        XCTAssertEqual(device.brightness, original, accuracy: 0.001)
        // The deferred send is the only thing that could overwrite the undo on
        // the wire, so its cancellation is the assertion; no clock wait needed.
        XCTAssertFalse(manager.pendingBrightnessDeviceIDsForTesting.contains(device.id),
                       "Undo must cancel the deferred brightness send")
    }

    @MainActor
    func testScheduleTakesOverAShowFromThePreShowLook() throws {
        let manager = LightManager(defaults: UserDefaults(suiteName: UUID().uuidString)!,
                                   persistenceStore: temporaryPersistenceStore())
        manager.enterDemoMode()
        defer { manager.exitDemoMode() }
        // A plain bulb, so restoring it is a colour rather than a matrix or zone layout.
        let room = try XCTUnwrap(manager.rooms.first { room in
            manager.devices(in: room).contains { !$0.isStale && $0.brand == .lifx && !$0.isLIFXLuna }
        })
        let light = try XCTUnwrap(manager.devices(in: room).first { !$0.isStale && $0.brand == .lifx && !$0.isLIFXLuna })
        let preShowColor = Color(red: 0.2, green: 0.4, blue: 0.6)
        light.isOn = true
        light.brightness = 0.8
        light.color = preShowColor
        var config = MusicModeConfiguration.configuration(for: .balanced)
        config.usesSyntheticDemoPattern = true
        manager.startMusicMode(configuration: config, scope: .room(room.id))
        XCTAssertEqual(manager.activeEffects[.room(room.id)], "music-pulse")
        // A show frame on the light, plus a slider send still in flight. The
        // room controls would stop the show themselves, so drive the
        // debounce directly to keep the show running into the schedule.
        light.color = Color(hue: 0.9, saturation: 1, brightness: 1)
        manager.previewBrightness(light, value: 0.11)
        XCTAssertTrue(manager.pendingBrightnessDeviceIDsForTesting.contains(light.id))
        manager.testSchedule(ScheduleEntry(hour: 9, minute: 0, action: .dim50), in: room)
        XCTAssertNil(manager.activeEffects[.room(room.id)], "Schedule must take over the show")
        XCTAssertEqual(light.color, preShowColor, "The action starts from the pre-show look")
        XCTAssertEqual(light.brightness, 0.5, accuracy: 0.001)
        XCTAssertFalse(manager.pendingBrightnessDeviceIDsForTesting.contains(light.id),
                       "Schedule brightness must not leave a deferred slider send")
    }

    @MainActor
    func testRunTestScheduleIsUndoable() throws {
        let manager = LightManager(defaults: UserDefaults(suiteName: UUID().uuidString)!,
                                   persistenceStore: temporaryPersistenceStore())
        manager.enterDemoMode()
        defer { manager.exitDemoMode() }
        let room = try XCTUnwrap(manager.rooms.first { !manager.devices(in: $0).isEmpty })
        let lights = manager.devices(in: room)
        for light in lights { light.brightness = 0.3 }
        manager.testSchedule(ScheduleEntry(hour: 9, minute: 0, action: .dim75), in: room)
        XCTAssertTrue(lights.allSatisfy { abs($0.brightness - 0.75) < 0.001 })
        manager.undo()
        XCTAssertTrue(lights.allSatisfy { abs($0.brightness - 0.3) < 0.001 }, "Run Test is undoable")
    }

    @MainActor
    func testScopedCaptureKeepsSavedTopologyAndDoesNotIncludeOtherRooms() throws {
        let manager = LightManager(defaults: UserDefaults(suiteName: UUID().uuidString)!,
                                   persistenceStore: temporaryPersistenceStore())
        manager.enterDemoMode()
        defer { manager.exitDemoMode() }
        let room = try XCTUnwrap(manager.rooms.first)
        let outside = try XCTUnwrap(manager.devices.last)
        manager.createRoom(name: "Outside")
        let outsideRoom = try XCTUnwrap(manager.rooms.first { $0.name == "Outside" })
        manager.assign(lightID: outside.id, toRoom: outsideRoom.id)
        let scopedRoom = try XCTUnwrap(manager.rooms.first { $0.id == room.id })
        manager.captureScene(name: "Only this room", scope: .room(scopedRoom.id))
        let scene = try XCTUnwrap(manager.scenes.last)
        XCTAssertEqual(Set(scene.snapshots.keys), Set(manager.devices(in: scopedRoom).map(\.id)))
        XCTAssertLessThan(scene.snapshots.count, manager.devices.count)
        for light in manager.devices(in: scopedRoom) {
            XCTAssertEqual(scene.snapshots[light.id]?.segments, manager.activeSegmentState(for: light.id))
            XCTAssertEqual(scene.snapshots[light.id]?.matrix, manager.activeLIFXMatrixState(for: light.id))
        }
        manager.captureScene(name: "Legacy all-lights capture")
        XCTAssertEqual(manager.scenes.last?.snapshots.count, manager.devices.count)
    }

    @MainActor
    func testBulkColorAndWhiteTouchOnlyTheirSelectionAndCanUndo() throws {
        let manager = LightManager(defaults: UserDefaults(suiteName: UUID().uuidString)!,
                                   persistenceStore: temporaryPersistenceStore())
        manager.enterDemoMode()
        defer { manager.exitDemoMode() }
        let lights = manager.devices.filter { !$0.isStale }
        let a = try XCTUnwrap(lights.first)
        let b = try XCTUnwrap(lights.last)
        let before = b.color.rgbComponents
        manager.setColor(deviceIDs: [a.id], color: .red)
        XCTAssertEqual(a.color.rgbComponents.r, 1, accuracy: 0.001)
        XCTAssertEqual(b.color.rgbComponents.r, before.r, accuracy: 0.001)
        XCTAssertTrue(manager.canUndo)
        let otherKelvin = b.kelvin
        manager.setKelvin(deviceIDs: [a.id], kelvin: 4200)
        XCTAssertEqual(a.kelvin, 4200)
        XCTAssertEqual(b.kelvin, otherKelvin)
        XCTAssertTrue(manager.isWhiteMode(a.id))
        manager.setColor(deviceIDs: [a.id], color: .blue)
        XCTAssertFalse(manager.isWhiteMode(a.id))
    }

    func testSpatialFieldVector2DInterpolationAndPlannerOrdering() throws {
        let topLeft = PlanAnchor(x: 0.06, y: 0.06)
        let bottomRight = PlanAnchor(x: 0.94, y: 0.94)
        let center = PlanAnchor(x: 0.50, y: 0.50)

        XCTAssertEqual(SpatialFieldVector.westToEast.fieldPosition(for: topLeft, fallbackIndex: 0, total: 2), 0, accuracy: 0.001)
        XCTAssertEqual(SpatialFieldVector.westToEast.fieldPosition(for: bottomRight, fallbackIndex: 1, total: 2), 1, accuracy: 0.001)
        XCTAssertEqual(SpatialFieldVector.northToSouth.fieldPosition(for: topLeft, fallbackIndex: 0, total: 2), 0, accuracy: 0.001)
        XCTAssertEqual(SpatialFieldVector.northToSouth.fieldPosition(for: bottomRight, fallbackIndex: 1, total: 2), 1, accuracy: 0.001)
        XCTAssertEqual(SpatialFieldVector.radialCenter.fieldPosition(for: center, fallbackIndex: 0, total: 2), 0, accuracy: 0.001)
        XCTAssertEqual(SpatialFieldVector.radialCenter.fieldPosition(for: bottomRight, fallbackIndex: 1, total: 2), 1, accuracy: 0.001)
        XCTAssertEqual(SpatialFieldVector.diagonalSweep.fieldPosition(for: topLeft, fallbackIndex: 0, total: 2), 0, accuracy: 0.001)
        XCTAssertEqual(SpatialFieldVector.diagonalSweep.fieldPosition(for: bottomRight, fallbackIndex: 1, total: 2), 1, accuracy: 0.001)

        let theme = try XCTUnwrap(LightingCatalog.themes.first)
        let fixtures = [
            ThemeFixture(id: "front-right", capability: .solid, kelvin: 3500, anchor: bottomRight),
            ThemeFixture(id: "back-left", capability: .solid, kelvin: 3500, anchor: topLeft)
        ]
        for vector in SpatialFieldVector.allCases {
            let planned = ThemePlanner.plan(theme, fixtures: fixtures, spatialField: vector)
            XCTAssertEqual(planned.fixtures.count, 2)
        }

        // Sub-fixture 2D matrix projection: westToEast varies across columns while northToSouth varies across rows
        let lunaFixture = ThemeFixture(id: "luna-8x8", capability: .matrix(productID: 215, width: 8, height: 8), kelvin: 3500, anchor: center)
        let matrixWE = try XCTUnwrap(ThemePlanner.plan(theme, fixtures: [lunaFixture], spatialField: .westToEast).fixtures.first?.matrix)
        let matrixNS = try XCTUnwrap(ThemePlanner.plan(theme, fixtures: [lunaFixture], spatialField: .northToSouth).fixtures.first?.matrix)
        XCTAssertEqual(matrixWE.colors.count, 64)
        XCTAssertEqual(matrixNS.colors.count, 64)
        // In westToEast, row 0 col 0 != row 0 col 7, while row 0 col 0 == row 7 col 0
        XCTAssertNotEqual(matrixWE.colors[0], matrixWE.colors[7])
        XCTAssertEqual(matrixWE.colors[0], matrixWE.colors[7 * 8])
        // In northToSouth, row 0 col 0 != row 7 col 0, while row 0 col 0 == row 0 col 7
        XCTAssertNotEqual(matrixNS.colors[0], matrixNS.colors[7 * 8])
        XCTAssertEqual(matrixNS.colors[0], matrixNS.colors[7])

        // Sub-fixture radialCenter segment projection: symmetric outward from the center segment
        let stripFixture = ThemeFixture(id: "strip-7", capability: .segments(count: 7, gradient: true, simultaneousZoneLimit: nil), kelvin: 3500, anchor: center)
        let radialSegs = try XCTUnwrap(ThemePlanner.plan(theme, fixtures: [stripFixture], spatialField: .radialCenter).fixtures.first?.segments?.colors)
        XCTAssertEqual(radialSegs.count, 7)
        XCTAssertEqual(radialSegs[0], radialSegs[6], "Radial center projects symmetrically to outer strip ends")
        XCTAssertEqual(radialSegs[1], radialSegs[5], "Radial center projects symmetrically to inner strip rings")
    }

    @MainActor
    func testSaveLookFromPlanDoesNotMutateLiveRoomOutputAndUndoRestoresDeletedLook() throws {
        let manager = LightManager(defaults: UserDefaults(suiteName: UUID().uuidString)!,
                                   persistenceStore: temporaryPersistenceStore())
        manager.enterDemoMode()
        defer { manager.exitDemoMode() }
        let room = try XCTUnwrap(manager.rooms.first)
        let firstDevice = try XCTUnwrap(manager.devices(in: room).first { !$0.isStale })
        let originalColor = firstDevice.color
        let initialSceneCount = manager.scenes.count
        let theme = try XCTUnwrap(LightingCatalog.themes.last)

        manager.saveLookFromPlan(
            name: "Silent Plan Look",
            theme: theme,
            deviceIDs: Set(room.lightIDs),
            in: .room(room.id),
            paletteAssignments: nil,
            spatialField: .diagonalSweep
        )

        XCTAssertEqual(manager.scenes.count, initialSceneCount + 1)
        XCTAssertEqual(firstDevice.color, originalColor, "Saving a Look without live preview must not mutate active fixtures")

        let savedLook = try XCTUnwrap(manager.scenes.last)
        manager.deleteScene(savedLook.id)
        manager.confirmationCoordinator.confirmPendingRequest()
        XCTAssertFalse(manager.scenes.contains { $0.id == savedLook.id })
        XCTAssertTrue(manager.canUndo)

        manager.undo()
        XCTAssertTrue(manager.scenes.contains { $0.id == savedLook.id }, "Cmd+Z undo() must restore a deleted Look")
    }
}

final class EffectOwnershipRegressionTests: XCTestCase {
    @MainActor
    func testUndoStopsRegularEffectBeforeRestoringItsBaseline() throws {
        let manager = makeManager()
        manager.enterDemoMode()
        defer { manager.exitDemoMode() }
        let room = try XCTUnwrap(manager.rooms.first)
        let light = try XCTUnwrap(manager.devices(in: room).first { !$0.isLIFXLuna })
        light.brightness = 0.31
        light.color = .orange
        let effect = try XCTUnwrap(LightingCatalog.effects.first { $0.id != "music-pulse" })
        let scope = LightScope.room(room.id)
        manager.startEffect(effect, scope: scope)
        XCTAssertNotNil(manager.animatingEffect(for: light.id))

        manager.undo()
        manager.renderEffectNowForTesting(scope: scope)
        XCTAssertNil(manager.activeEffects[scope])
        XCTAssertNil(manager.animatingEffect(for: light.id))
        XCTAssertEqual(light.brightness, 0.31, accuracy: 0.0001)
        XCTAssertEqual(light.color.rgbDistance(to: .orange), 0, accuracy: 0.0001)
    }

    @MainActor
    func testUndoStopsMusicSessionAndRestoresItsBaseline() throws {
        let manager = makeManager()
        manager.enterDemoMode()
        defer { manager.exitDemoMode() }
        let room = try XCTUnwrap(manager.rooms.first)
        let light = try XCTUnwrap(manager.devices(in: room).first { !$0.isLIFXLuna })
        light.brightness = 0.28
        light.color = .orange
        var configuration = MusicModeConfiguration.configuration(for: .balanced)
        configuration.usesSyntheticDemoPattern = true
        let scope = LightScope.room(room.id)
        manager.startMusicMode(configuration: configuration, scope: scope)
        manager.musicModeController.renderNowForTesting()
        manager.undo()
        manager.musicModeController.renderNowForTesting()
        XCTAssertNil(manager.activeEffects[scope])
        XCTAssertTrue(manager.musicModeController.activeScopeIDs.isEmpty)
        XCTAssertEqual(light.brightness, 0.28, accuracy: 0.0001)
        XCTAssertEqual(light.color.rgbDistance(to: .orange), 0, accuracy: 0.0001)
    }

    @MainActor
    func testRoomAssignmentCannotExpandAnExistingEffectsTargets() throws {
        let manager = makeManager()
        manager.enterDemoMode()
        defer { manager.exitDemoMode() }
        let firstRoom = try XCTUnwrap(manager.rooms.first)
        let outside = try XCTUnwrap(manager.devices.first { !$0.isStale && $0.brand == .govee })
        manager.createRoom(name: "Outside")
        let otherRoom = try XCTUnwrap(manager.rooms.first { $0.name == "Outside" })
        manager.assign(lightID: outside.id, toRoom: otherRoom.id)
        outside.color = .orange
        outside.brightness = 0.31
        let effect = try XCTUnwrap(LightingCatalog.effects.first { $0.id != "music-pulse" })
        let scope = LightScope.room(firstRoom.id)
        manager.startEffect(effect, scope: scope)
        manager.assign(lightID: outside.id, toRoom: firstRoom.id)
        for _ in 0..<5 { manager.renderEffectNowForTesting(scope: scope) }

        XCTAssertNil(manager.animatingEffect(for: outside.id))
        XCTAssertEqual(outside.brightness, 0.31, accuracy: 0.0001)
        XCTAssertEqual(outside.color.rgbDistance(to: .orange), 0, accuracy: 0.0001)
        manager.stopEffect(scope: scope)
        XCTAssertEqual(outside.brightness, 0.31, accuracy: 0.0001)
    }

    @MainActor
    func testMovedOwnedLightRetainsItsShowUntilAnotherActionTakesOver() throws {
        let manager = makeManager()
        manager.enterDemoMode()
        defer { manager.exitDemoMode() }
        let firstRoom = try XCTUnwrap(manager.rooms.first)
        let light = try XCTUnwrap(manager.devices(in: firstRoom).first { !$0.isLIFXLuna })
        manager.createRoom(name: "Outside")
        let otherRoom = try XCTUnwrap(manager.rooms.first { $0.name == "Outside" })
        let effect = try XCTUnwrap(LightingCatalog.effects.first { $0.id != "music-pulse" })
        let scope = LightScope.room(firstRoom.id)
        manager.startEffect(effect, scope: scope)
        manager.assign(lightID: light.id, toRoom: otherRoom.id)
        light.brightness = 0
        for _ in 0..<5 { manager.renderEffectNowForTesting(scope: scope) }
        XCTAssertGreaterThan(light.brightness, 0, "Existing ownership is independent of subsequent room membership")
        XCTAssertEqual(manager.animatingEffect(for: light.id)?.scope, scope)
        manager.setBrightness(deviceIDs: [light.id], value: 0.42)
        manager.renderEffectNowForTesting(scope: scope)
        XCTAssertNil(manager.activeEffects[scope])
        XCTAssertEqual(light.brightness, 0.42, accuracy: 0.0001)
    }

    @MainActor
    private func makeManager() -> LightManager {
        LightManager(defaults: UserDefaults(suiteName: "LumenDeskTests.EffectOwnership.\(UUID().uuidString)")!,
                     persistenceStore: temporaryPersistenceStore())
    }
}

/// Region edits must stay narrower than room-level bulk controls.
final class SpectrumRegionSelectionTests: XCTestCase {
    func testNoneAndRemovedRegionsNeverExpandToTheWholeFixture() {
        let available: Set<Int> = [1, 2, 3, 4]
        XCTAssertTrue(SpectrumRegionSelection.targets(selected: [], available: available).isEmpty)
        XCTAssertTrue(SpectrumRegionSelection.targets(selected: [99], available: available).isEmpty)
        XCTAssertEqual(SpectrumRegionSelection.targets(selected: [2, 99], available: available), [2])
        XCTAssertEqual(SpectrumRegionSelection.targets(selected: available, available: available), available)
    }

    func testExactLunaChromaKeepsDarkZonesDarkAndPreservesTheirWhitePoint() {
        let dark = LIFXMatrixColor(hue: 100, saturation: 200, brightness: 0, kelvin: 2800)
        let changed = dark.settingChroma(.blue)
        XCTAssertEqual(changed.brightness, 0)
        XCTAssertEqual(changed.kelvin, 2800)
        XCTAssertGreaterThan(changed.saturation, 65000)
        XCTAssertNotEqual(changed.hue, dark.hue)
        let lit = dark.settingBrightness(0.42)
        XCTAssertEqual(lit.settingChroma(.red).brightness, lit.brightness)
        XCTAssertEqual(lit.settingChroma(.red).kelvin, lit.kelvin)
    }

    func testLunaSelectionExcludesTheFourNonexistentCorners() {
        let corners: Set<Int> = [0, 4, 25, 29]
        let face = Set(0..<30).subtracting(corners)
        let targets = SpectrumRegionSelection.targets(selected: Set(0..<30), available: face)
        XCTAssertEqual(targets.count, 26)
        XCTAssertTrue(targets.isDisjoint(with: corners))
    }
}

/// Opt-in rendered review, separate from behavioral tests. NSHostingView renders
/// production SwiftUI in a real AppKit window; these are not mockup screenshots.
/// No LightManager.start(), UDP clients, microphone or screen capture is used.
#if os(macOS)
final class SpectrumEditorLifecycleTests: XCTestCase {
    @MainActor
    func testClosingGoveeEditorAfterShowTakeoverPreservesOutputAndKeepsDraft() async throws {
        let manager = LightManager(defaults: UserDefaults(suiteName: UUID().uuidString)!,
                                   persistenceStore: temporaryPersistenceStore())
        manager.enterDemoMode()
        defer { manager.exitDemoMode() }
        let light = try XCTUnwrap(manager.devices.first { manager.segmentProfile(for: $0)?.layout == .cobStrip })
        let applied = manager.segmentState(for: light)
        manager.applySegments(light, state: applied)
        var pending = applied
        pending.colors[0] = GoveeSegmentColor(color: .red, brightness: 0.23)
        let appeared = expectation(description: "Editor mounted")
        let disappeared = expectation(description: "Draft retained on close")
        var retained: GoveeSegmentState?
        let editor = GoveeSegmentEditorView(device: light, initialDraft: pending, onDraftChange: {
            retained = $0
            disappeared.fulfill()
        }).environmentObject(manager).onAppear { appeared.fulfill() }
        let host = NSHostingView(rootView: AnyView(editor))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 800),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        await fulfillment(of: [appeared], timeout: 3)

        let effect = try XCTUnwrap(LightingCatalog.effects.first { $0.id != "music-pulse" })
        manager.startEffect(effect, scope: .all)
        XCTAssertNotNil(manager.animatingEffect(for: light.id))
        let outputColors = manager.segmentState(for: light).colors
        host.rootView = AnyView(EmptyView())
        await fulfillment(of: [disappeared], timeout: 3)

        XCTAssertEqual(manager.segmentState(for: light).colors, outputColors,
                       "Closing the editor must not overwrite output after a show takes ownership")
        XCTAssertEqual(retained?.colors, pending.colors, "The unapplied draft must survive navigation")
        XCTAssertNotNil(manager.animatingEffect(for: light.id))
        manager.stopAllEffects()
    }
}

final class RoomCanvasRenderTests: XCTestCase {
    @MainActor
    func testRenderReviewStates() async throws {
        guard ProcessInfo.processInfo.environment["LUMENDESK_RENDER_QA"] == "1" else {
            throw XCTSkip("Set LUMENDESK_RENDER_QA=1 to capture production SwiftUI views.")
        }
        let manager = LightManager(defaults: UserDefaults(suiteName: UUID().uuidString)!,
                                   persistenceStore: temporaryPersistenceStore())
        manager.enterDemoMode()
        defer { manager.exitDemoMode() }

        try await capture("room-canvas-620", RoomCanvasShellView(), manager, width: 620, height: 850)
        try await capture("room-canvas-1100", RoomCanvasShellView(), manager, width: 1100, height: 900)
        try await capture("room-canvas-1280", RoomCanvasShellView(), manager, width: 1280, height: 800)
        try await capture("room-canvas-1440", RoomCanvasShellView(), manager, width: 1440, height: 1000)
        try await capture("room-canvas-settings", RoomCanvasSettingsView(), manager, width: 640, height: 520)
        try await capture("settings-network", RoomCanvasSettingsView(initialTab: .network),
                          manager, width: 640, height: 620)
        let room = try XCTUnwrap(manager.rooms.first)
        // Exercise the real guide preference and focused inspector without
        // entering a design into the user's workspace or changing an anchor.
        let guideSuite = UUID().uuidString
        let preferences = try XCTUnwrap(UserDefaults(suiteName: guideSuite))
        defer { preferences.removePersistentDomain(forName: guideSuite) }
        preferences.set(RoomGuide.bedroom.rawValue, forKey: RoomGuide.key(for: room.id))
        let session = RoomCanvasSessionStore()
        let fixtures = manager.devices(in: room)
        session.select(room, devices: fixtures)
        let focus = try XCTUnwrap(fixtures.first { !$0.isStale && $0.isOn })
        session.chooseLight(focus.id, extending: false)
        try await capture("room-furnished", RoomCanvasWorkspace(room: room, session: session)
            .defaultAppStorage(preferences), manager, width: 1062, height: 800)

        let sampleLook = try XCTUnwrap(manager.scenes.first)
        let review = try XCTUnwrap(session.plan(for: sampleLook, manager: manager))
        XCTAssertEqual(review.overlap, [focus.id])
        try await capture("look-review", SavedLookReview(plan: review, apply: { _ in }),
                          manager, width: 490, height: 510)

        try await capture("look-composer-680", LookComposerView(
            room: room
        ), manager, width: 680, height: 900)
        try await capture("look-composer-1040", LookComposerView(
            room: room
        ), manager, width: 1040, height: 1000)
        // Polar light pages: demo fixtures where the Sample Room has the
        // model, stand-alone devices (never added to the manager, so nothing
        // can be sent) for the rest of the owned set.
        for device in manager.devices where LightPageModel.resolve(device).isDedicatedPage {
            try await capture("light-page-\((device.sku ?? "lifx-\(device.productID ?? 0)").replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: " ", with: "-"))",
                              LightPageView(device: device), manager, width: 1280, height: 900)
        }
        // The Uplighter's section cards run below the default frame; show
        // them whole, ripple flow included.
        if let uplighter = manager.devices.first(where: { $0.sku == "H60B0" }) {
            try await capture("light-page-H60B0-sections", LightPageView(device: uplighter), manager,
                              width: 1280, height: 1320)
        }
        let standalone: [(String, LightDevice)] = [
            ("light-page-H70B1", LightDevice(id: "govee:render-curtain", brand: .govee, backendID: "render-curtain",
                                             name: "Bedroom Curtain", address: "0.0.0.0", sku: "H70B1", isOn: true,
                                             brightness: 0.68, color: Color(hex: 0x2EE6A6))),
            ("light-page-H612B", LightDevice(id: "govee:render-strip", brand: .govee, backendID: "render-strip",
                                             name: "H612B 551F", address: "0.0.0.0", sku: "H612B", isOn: true,
                                             brightness: 0.55, color: Color(hex: 0x4F8CFF))),
            ("light-page-H608B", LightDevice(id: "govee:render-pods", brand: .govee, backendID: "render-pods",
                                             name: "H608B 4D21", address: "0.0.0.0", sku: "H608B", isOn: true,
                                             brightness: 0.7, color: Color(hex: 0xF5B84B))),
            ("light-page-H6062-setup", LightDevice(id: "govee:render-glide-new", brand: .govee, backendID: "render-glide-new",
                                                   name: "Glide 0C3A", address: "0.0.0.0", sku: "H6062", isOn: true,
                                                   brightness: 0.6, color: Color(hex: 0x7EB6FF))),
            ("light-page-H6062", LightDevice(id: "govee:render-glide", brand: .govee, backendID: "render-glide",
                                             name: "Desk Glide", address: "0.0.0.0", sku: "H6062", isOn: true,
                                             brightness: 0.8, color: Color(hex: 0x7EB6FF))),
            ("light-page-lifx-129", LightDevice(id: "lifx:render-bulb", brand: .lifx, backendID: "render-bulb",
                                                name: "Overhead 2", address: "0.0.0.0", productID: 129, isOn: true,
                                                brightness: 0.55, color: Color(hex: 0xFFB765)))
        ]
        // Stored layouts only (nothing is sent): a 6 + 1 Glide chain in a
        // cool-to-warm sweep, and string pods holding mixed white points.
        let glideStops = [Color(hex: 0x4F8CFF), Color(hex: 0x9B6BFF), Color(hex: 0xFF4FA3), Color(hex: 0xF5B84B)]
        manager.goveeSegmentStates["govee:render-glide"] = GoveeSegmentState(
            colors: (0..<28).map { index in
                GoveeSegmentColor(color: glideStops[index * glideStops.count / 28])
            })
        GlideChainStore.save(.kitSixPlusOne, deviceID: "govee:render-glide")
        defer {
            GlideChainStore.save(nil, deviceID: "govee:render-glide")
            GlideChainStore.save(nil, deviceID: "govee:render-glide-new")
        }
        let podCount = GoveeSegmentProfile.detect(sku: "H608B")?.defaultSegmentCount ?? 8
        let podWhites = [2_700, 3_700, 4_600, 5_600, 6_500]
        manager.goveeSegmentStates["govee:render-pods"] = GoveeSegmentState(
            colors: (0..<podCount).map { .white(kelvin: podWhites[$0 % podWhites.count]) })
        for (name, device) in standalone {
            try await capture(name, LightPageView(device: device), manager, width: 1280, height: 900)
        }
        try await capture("looks-library", LooksLibraryView(room: room, review: { _ in }, compose: {}), manager, width: 860, height: 620)
        // Polar screens: Add lights (3 steps), Nanoleaf pairing, Live and
        // the empty room. The Sample Room keeps every one of them offline.
        try await capture("add-lights-discover", AddOrRepairRoomView(selectedRoomID: .constant(room.id), onFinish: {}),
                          manager, width: 820, height: 640)
        try await capture("add-lights-place", AddOrRepairRoomView(selectedRoomID: .constant(room.id), onFinish: {},
                                                                  initialStep: .place),
                          manager, width: 820, height: 640)
        let shapes = NanoleafCandidate(id: "render-shapes", name: "Shapes E8FF",
                                       endpoint: try NanoleafEndpoint(host: "192.0.2.10", port: 16021), model: "NL42")
        try await capture("nanoleaf-pairing", NanoleafPairingView(candidate: shapes, preferredRoomID: room.id,
                                                                  initialPhase: .listening(elapsed: 11)),
                          manager, width: 520, height: 660)
        try await capture("nanoleaf-pairing-failed", NanoleafPairingView(
            candidate: shapes, preferredRoomID: room.id,
            initialPhase: .failed(NanoleafPairingGuide(family: .shapes).retry)
        ), manager, width: 520, height: 660)
        let bulb = NanoleafCandidate(id: "render-bulb", name: "Essentials A19 2E7",
                                     endpoint: try NanoleafEndpoint(host: "192.0.2.11", port: 16021), model: "NL75K1")
        try await capture("nanoleaf-pairing-bulb", NanoleafPairingView(candidate: bulb, preferredRoomID: room.id),
                          manager, width: 520, height: 660)
        try await capture("nanoleaf-pairing-address", NanoleafPairingView(preferredRoomID: room.id, initialHost: "192.0.2.12"),
                          manager, width: 520, height: 760)
        try await capture("live", RoomLiveView(room: room), manager, width: 960, height: 640)
        try await capture("empty-room", RoomCanvasEmptyState(openSetup: {}), manager, width: 1000, height: 640)
        #if os(macOS)
        try await capture("menu-bar-extra", MenuBarPopoverView(), manager, width: 340, height: 500)
        // A second room shows the room switcher; Sample Room stays offline.
        _ = manager.addRoom(named: "Hall")
        try await capture("menu-bar-extra-rooms", MenuBarPopoverView(), manager, width: 340, height: 540)
        #endif

        let theme = try XCTUnwrap(LightingCatalog.theme(withID: "aurora"))
        for brush in [LookBrush.spatialWash, .gradient] {
            try await capture("look-preview-\(brush.id)", ComposerRoomPreview(
                room: room, lights: manager.devices(in: room), targetIDs: Set(room.lightIDs),
                theme: brush.applying(to: theme), paletteAssignments: nil,
                spatialField: .themeDefault
            ), manager, width: 680, height: 360)
        }
    }

    /// A grayscale render can look plausible while losing every tint.
    /// Inspect a bright patch of the nightstand on the actual native layer,
    /// without the colored fixture markers or the room's direct glow.
    @MainActor
    func testBedroomPreservesColorAndDimsWhenOff() async throws {
        @MainActor func sample(_ tint: Color) async throws -> NSColor {
            let floor = BedroomFloor(tints: [tint, .black, .black, .black, .black],
                                     mirrored: false, subdued: false)
                .frame(width: 480, height: 320)
            let host = NSHostingView(rootView: floor)
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 320),
                                  styleMask: [.borderless], backing: .buffered, defer: false)
            window.contentView = host
            window.orderFront(nil)
            defer { window.orderOut(nil) }
            try await Task.sleep(nanoseconds: 180_000_000)
            host.layoutSubtreeIfNeeded()
            host.displayIfNeeded()
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            // Check the nightstand in either bitmap coordinate convention.
            let samples = [1, 4].compactMap { row in
                bitmap.colorAt(x: bitmap.pixelsWide / 5, y: bitmap.pixelsHigh * row / 5)?.usingColorSpace(.sRGB)
            }
            return try XCTUnwrap(samples.max(by: { $0.redComponent < $1.redComponent }))
        }
        let dark = try await sample(.black)
        let lit = try await sample(Color(red: 1, green: 0, blue: 0))
        XCTAssertLessThan(dark.redComponent, 0.5)
        XCTAssertGreaterThan(lit.redComponent, dark.redComponent + 0.25)
        XCTAssertGreaterThan(lit.redComponent, lit.blueComponent + 0.25)
    }

    @MainActor
    private func capture<Content: View>(_ name: String, _ content: Content, _ manager: LightManager,
                                       width: CGFloat, height: CGFloat) async throws {
        let root = content.environmentObject(manager).preferredColorScheme(.dark)
            .frame(width: width, height: height).background(Lumen.canvas)
        let host = NSHostingView(rootView: root)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: height),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        try await Task.sleep(nanoseconds: 180_000_000)
        host.layoutSubtreeIfNeeded()
        host.displayIfNeeded()
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let data = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        let directory = URL(fileURLWithPath: ProcessInfo.processInfo.environment["LUMENDESK_RENDER_DIRECTORY"]
                            ?? NSTemporaryDirectory()).appendingPathComponent("LumenDesk-Direction-A-Visual-QA")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: directory.appendingPathComponent("\(name).png"))
        let jpeg = try XCTUnwrap(bitmap.representation(
            using: .jpeg,
            properties: [.compressionFactor: 0.78]
        ))
        try jpeg.write(to: directory.appendingPathComponent("\(name).jpg"))
        XCTAssertGreaterThan(data.count, 1000, "Rendering produced no useful image")
    }
}

#endif
