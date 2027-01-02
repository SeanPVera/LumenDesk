import SwiftUI
import XCTest
@testable import LumenDesk

/// Where the person is and who their controls change, for one-column and
/// two-column windows alike. (LD-01, LD-07, LD-08, LD-09)
@MainActor
final class RoomSessionTests: XCTestCase {
    private func lights(_ names: String...) -> [LightDevice] {
        names.map { LightDevice(id: $0, brand: .lifx, backendID: $0, name: $0, address: "192.0.2.1") }
    }

    // MARK: LD-01

    func testEveryWayIntoARoomEndsInTheSamePlace() {
        let devices = lights("lamp", "bedside", "hall")
        let bedroom = Room(name: "Bedroom", lightIDs: ["lamp", "bedside"]), hallway = Room(name: "Hallway", lightIDs: ["hall"])
        let rooms = [bedroom, hallway]
        let session = RoomCanvasSessionStore()
        session.reconcile(rooms: rooms, devices: devices)
        XCTAssertTrue(session.compactPath.isEmpty, "A compact window opens on the list")

        session.select(bedroom, devices: devices)
        XCTAssertEqual(session.compactPath, [.room])
        XCTAssertEqual(session.selectedRoomID, bedroom.id)
        XCTAssertEqual(session.availableIDs, ["lamp", "bedside"])

        // Back, then the same room again: a second tap must open it too.
        session.setCompactPath([])
        XCTAssertEqual(session.selectedRoomID, bedroom.id)
        session.select(bedroom, devices: devices)
        XCTAssertEqual(session.compactPath, [.room])

        // Setup's Open room and the menu bar go by ID.
        session.setCompactPath([])
        XCTAssertTrue(session.select(roomID: hallway.id, rooms: rooms, devices: devices))
        XCTAssertEqual(session.compactPath, [.room])
        XCTAssertEqual(session.availableIDs, ["hall"])
        XCTAssertFalse(session.select(roomID: UUID(), rooms: rooms, devices: devices))
        XCTAssertEqual(session.selectedRoomID, hallway.id, "An unknown room goes nowhere")
    }

    func testBackFromALightReturnsToItsRoomAndSoDoesTheSystemsBack() {
        let devices = lights("lamp", "bedside")
        let room = Room(name: "Bedroom", lightIDs: ["lamp", "bedside"])
        let session = RoomCanvasSessionStore()
        session.select(room, devices: devices)
        session.openLightPage("lamp")
        XCTAssertEqual(session.compactPath, [.room, .light])
        session.openLightPage("bedside")
        XCTAssertEqual(session.compactPath, [.room, .light], "Next doesn't stack pages")

        session.closeLightPage()
        XCTAssertEqual(session.compactPath, [.room])
        XCTAssertNil(session.editorDeviceID)

        session.openLightPage("lamp")
        session.setCompactPath([.room])
        XCTAssertNil(session.editorDeviceID, "A swipe back closes the page for a wide window too")
        XCTAssertEqual(session.selectedRoomID, room.id)
    }

    func testRotatingKeepsTheRoomAndLightThatWereOpen() {
        let devices = lights("lamp", "bedside")
        let room = Room(name: "Bedroom", lightIDs: ["lamp", "bedside"])
        let session = RoomCanvasSessionStore()
        session.select(room, devices: devices)
        session.openLightPage("lamp")
        // The split view reads the same two values the compact stack does.
        session.reconcile(rooms: [room], devices: devices)
        XCTAssertEqual(session.selectedRoomID, room.id)
        XCTAssertEqual(session.editorDeviceID, "lamp")
        XCTAssertEqual(session.compactPath, [.room, .light])
    }

    func testADeletedRoomGoesBackToTheListInsteadOfSwappingInAnother() {
        let devices = lights("lamp", "hall")
        let bedroom = Room(name: "Bedroom", lightIDs: ["lamp"]), hallway = Room(name: "Hallway", lightIDs: ["hall"])
        let session = RoomCanvasSessionStore()
        session.select(bedroom, devices: devices)
        session.reconcile(rooms: [hallway], devices: devices)
        XCTAssertTrue(session.compactPath.isEmpty)
    }

    func testTheSampleRoomOpensLikeAnyOtherRoom() throws {
        let rig = LightRig()
        rig.manager.enterDemoMode()
        defer { rig.manager.exitDemoMode() }
        let room = try XCTUnwrap(rig.manager.rooms.first)
        let session = RoomCanvasSessionStore()
        XCTAssertTrue(session.select(roomID: room.id, rooms: rig.manager.rooms, devices: rig.manager.devices))
        XCTAssertEqual(session.compactPath, [.room])
        XCTAssertFalse(session.availableIDs.isEmpty)
    }

    // MARK: LD-07

    func testOneTapDimsOnlyThatLight() async throws {
        for count in [4, 1] {
            let rig = LightRig()
            var all: [LightDevice] = []
            for name in ["Bedside", "Lamp", "Shelf", "Desk"].prefix(count) { all.append(try await rig.addLIFX(name)) }
            let room = try rig.room("Bedroom", all)
            let session = RoomCanvasSessionStore()
            session.select(room, devices: rig.manager.devices)
            let bedside = all[0]

            session.tapLight(bedside.id, focuses: true)
            let names = Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0.label) })
            XCTAssertEqual(session.target.title(names: names, available: session.availableIDs), "Bedside")
            rig.manager.setBrightness(deviceIDs: session.target.deviceIDs(in: session.availableIDs), value: 0.2)
            try await rig.quiet()
            XCTAssertEqual(rig.lifx.lights, [bedside.backendID], "\(count) lights: only Bedside is sent anything")
            XCTAssertEqual(bedside.brightness, 0.2, accuracy: 0.001)

            // Tapping it again does not clear the target into the whole room.
            session.tapLight(bedside.id, focuses: true)
            XCTAssertEqual(session.target, .lights([bedside.id]))
        }
    }

    func testAddingLightsTakesSelectMode() {
        let session = RoomCanvasSessionStore()
        session.select(Room(name: "Bedroom", lightIDs: ["a", "b", "c"]), devices: lights("a", "b", "c"))
        session.tapLight("a", focuses: true)
        session.tapLight("b", focuses: true)
        XCTAssertEqual(session.target, .lights(["b"]), "A plain tap moves the focus")
        session.beginSelecting()
        session.tapLight("c", focuses: true)
        XCTAssertEqual(session.target, .lights(["b", "c"]))
        session.tapLight("b", focuses: true)
        XCTAssertEqual(session.target, .lights(["c"]))
        session.endSelecting()
        session.tapLight("a", focuses: true)
        XCTAssertEqual(session.target, .lights(["a"]))
    }

    func testSelectingFromTheWholeRoomStartsEmpty() {
        let session = RoomCanvasSessionStore()
        session.select(Room(name: "Bedroom", lightIDs: ["a", "b"]), devices: lights("a", "b"))
        session.beginSelecting()
        XCTAssertEqual(session.target, .lights([]))
        session.tapLight("a", focuses: true)
        XCTAssertEqual(session.target, .lights(["a"]), "The first tap picks one light rather than dropping one")
    }

    func testPatternProtectionIncludesTheColourOfUnlitZones() {
        let red = GoveeSegmentColor(hex: 0xFF0000)
        let dimRed = GoveeSegmentColor(hex: 0xFF0000, brightness: 0.2, isOn: false)
        let blue = GoveeSegmentColor(hex: 0x0000FF, isOn: false)
        XCTAssertFalse(GoveeSegmentEditorView.hasPattern(GoveeSegmentState(colors: [red, dimRed])))
        XCTAssertTrue(GoveeSegmentEditorView.hasPattern(GoveeSegmentState(colors: [red, blue])))
    }

    func testPrecisionInputsRespectTargetLimits() {
        XCTAssertEqual(RoomValueInput.parse(" 2700 ", in: 2500...6500), 2700)
        XCTAssertNil(RoomValueInput.parse("1800", in: 2500...6500))
        XCTAssertNil(RoomValueInput.parse("9000", in: 2500...6500))
        for invalid in ["", "0", "101", "-2", "62%", "3.5"] {
            XCTAssertNil(RoomValueInput.parse(invalid, in: 1...100))
        }
        XCTAssertEqual(RoomValueInput.parse("100", in: 1...100), 100)
    }

    func testWorkspaceRespondsToWindowAndTextSize() {
        let wide = CGSize(width: 790, height: 670)
        XCTAssertTrue(RoomWorkspaceLayout.usesInspector(size: wide, accessibilityText: false))
        XCTAssertFalse(RoomWorkspaceLayout.usesInspector(size: wide, accessibilityText: true))
        XCTAssertFalse(RoomWorkspaceLayout.usesInspector(size: CGSize(width: 744, height: 1050), accessibilityText: false))
        XCTAssertFalse(RoomWorkspaceLayout.usesInspector(size: CGSize(width: 844, height: 375), accessibilityText: false))
        XCTAssertFalse(RoomWorkspaceLayout.usesInspector(size: CGSize(width: 375, height: 600), accessibilityText: false))
    }

    func testRoomLayoutReservesTheDockAndQuickLooksAt375Points() {
        let shortHeight: CGFloat = 667 - 64
        let reserved: CGFloat = 184 + 44 + 112 + 32
        let height = RoomWorkspaceLayout.compactHeight(count: 5, height: shortHeight, reserved: reserved)
        XCTAssertEqual(height + reserved, shortHeight)
        XCTAssertGreaterThanOrEqual(height, 220)
        XCTAssertTrue(RoomWorkspaceLayout.usesPortraitInspector(
            size: CGSize(width: 744, height: 1050), accessibilityText: false))
        XCTAssertFalse(RoomWorkspaceLayout.usesPortraitInspector(
            size: CGSize(width: 744, height: 1050), accessibilityText: true))
        XCTAssertFalse(RoomWorkspaceLayout.usesPortraitInspector(
            size: CGSize(width: 375, height: 812), accessibilityText: false))
    }

    func testGuideMirroringChangesTheLightPassAndNeverMovesAnAnchor() {
        let sample = Room(name: "Sample Room")
        XCTAssertEqual(RoomGuide.initial(for: sample, demo: true), .bedroom)
        XCTAssertEqual(RoomGuide.initial(for: sample, demo: false), .outline)
        XCTAssertEqual(RoomGuide.initial(for: Room(name: "Bedroom"), demo: false), .outline)
        let point = BedroomLighting.points[0]
        XCTAssertEqual(BedroomLighting.weight(at: point, from: point, mirrored: false), 1)
        XCTAssertLessThan(BedroomLighting.weight(at: point, from: point, mirrored: true), 0.01)
        let pass = BedroomLighting.Source(position: point, color: .red, brightness: 0.8)
        let output = BedroomLighting.tints(from: [pass], mirrored: false)
        XCTAssertEqual(output.count, 5)
        XCTAssertGreaterThan(output[0].rgbComponents.r, output[2].rgbComponents.r)
        XCTAssertEqual(BedroomLighting.tints(from: [], mirrored: false)[0].rgbComponents.r, 0, accuracy: 0.001)
    }

    func testSavedLookOverlapAndOtherRoomRequireSeparateChoices() throws {
        let bedroom = Room(name: "Bedroom", lightIDs: ["bed", "desk", "missing", "lamp"])
        let hall = Room(name: "Hall", lightIDs: ["hall"])
        let state = DeviceSnapshot(isOn: true, brightness: 0.42, hue: 0.2, saturation: 0.6)
        let look = LightingScene(name: "Dusk", snapshots: ["desk": state, "bed": state, "missing": state])
        func plan(_ target: RoomTarget, in origin: Room) -> SavedLookPlan? {
            SavedLookPlan(look: look, rooms: [bedroom, hall], currentID: origin.id,
                          target: target, available: ["bed", "desk", "lamp", "hall"])
        }
        let focus = try XCTUnwrap(plan(.lights(["bed"]), in: bedroom))
        XCTAssertEqual(focus.recipients(.selected), ["bed"])
        XCTAssertEqual(focus.saved, ["bed", "desk"])
        XCTAssertEqual(focus.omittedCount, 1)
        XCTAssertNil(plan(.lights([]), in: bedroom))
        XCTAssertNil(plan(.lights(["missing"]), in: bedroom))
        XCTAssertNil(plan(.lights([]), in: hall))
        let outside = try XCTUnwrap(plan(.lights(["lamp"]), in: bedroom))
        XCTAssertTrue(outside.recipients(.selected).isEmpty)
        let different = try XCTUnwrap(plan(.wholeRoom, in: hall))
        XCTAssertTrue(different.changesRoom)
        XCTAssertTrue(different.recipients(.selected).isEmpty)
        XCTAssertEqual(different.recipients(.saved), ["bed", "desk"])
    }

    func testSavedLookReviewSendsOnlyToApprovedLightsAndRejectsAStaleReview() async throws {
        let rig = LightRig()
        let first = try await rig.addLIFX("Bedside")
        let second = try await rig.addLIFX("Desk")
        let room = try rig.room("Bedroom", [first, second])
        let state = DeviceSnapshot(isOn: true, brightness: 0.24, hue: 0.1, saturation: 0.8)
        let look = try XCTUnwrap(rig.manager.saveComposedLook(name: "Dusk",
                                                            snapshots: [first.id: state, second.id: state]))
        let session = RoomCanvasSessionStore()
        session.select(room, devices: rig.manager.devices)
        session.chooseLight(first.id, extending: false)
        rig.lifx.clear()
        session.review(look, manager: rig.manager)
        XCTAssertEqual(session.presentedSheet, .savedLook)
        let plan = try XCTUnwrap(session.savedLookPlan)
        XCTAssertTrue(rig.lifx.log.isEmpty)
        session.selectNone()
        session.apply(plan, choice: .saved, manager: rig.manager)
        try await rig.quiet()
        XCTAssertTrue(rig.lifx.log.isEmpty)
        session.chooseLight(first.id, extending: false)
        session.apply(plan, choice: .selected, manager: rig.manager)
        try await rig.quiet()
        XCTAssertEqual(rig.lifx.lights, [first.backendID])
        XCTAssertEqual(session.target, .lights([first.id]))
        rig.lifx.clear()
        session.apply(plan, choice: .saved, manager: rig.manager)
        try await rig.quiet()
        XCTAssertTrue(rig.lifx.lights.contains(second.backendID))
        XCTAssertEqual(session.target, .lights([first.id, second.id]))
    }

    func testApplyingALookKeepsTheWholeRoomAsTheTarget() async throws {
        let rig = LightRig()
        let first = try await rig.addLIFX("Bedside")
        let second = try await rig.addLIFX("Desk")
        let room = try rig.room("Bedroom", [first, second])
        let state = DeviceSnapshot(isOn: true, brightness: 0.24, hue: 0.1, saturation: 0.8)
        let look = try XCTUnwrap(rig.manager.saveComposedLook(name: "Dusk", snapshots: [first.id: state]))
        let session = RoomCanvasSessionStore()
        session.select(room, devices: rig.manager.devices)
        rig.lifx.clear()

        let plan = try XCTUnwrap(session.plan(for: look, manager: rig.manager))
        session.apply(plan, choice: .saved, manager: rig.manager)
        try await rig.quiet()
        XCTAssertEqual(rig.lifx.lights, [first.backendID], "The Look still goes only to its own light")
        XCTAssertEqual(session.target, .wholeRoom, "The next control is still for the whole room")
    }

    func testBackToTheRoomListDropsASelectionItCannotShow() async throws {
        let rig = LightRig()
        let first = try await rig.addLIFX("Bedside")
        let second = try await rig.addLIFX("Desk")
        let room = try rig.room("Bedroom", [first, second])
        let state = DeviceSnapshot(isOn: true, brightness: 0.24, hue: 0.1, saturation: 0.8)
        let look = try XCTUnwrap(rig.manager.saveComposedLook(name: "Dusk", snapshots: [first.id: state]))
        let session = RoomCanvasSessionStore()
        session.select(room, devices: rig.manager.devices)
        session.beginSelecting()
        XCTAssertNil(session.plan(for: look, manager: rig.manager), "None stays none inside the room")

        session.setCompactPath([])
        XCTAssertEqual(session.target, .wholeRoom)
        XCTAssertNotNil(session.plan(for: look, manager: rig.manager), "The list offers the Look again")
    }

    func testTheRoomListStaysOpenOnlyWhereBothColumnsFit() {
        for size in [CGSize(width: 1133, height: 690), CGSize(width: 1366, height: 970)] {
            XCTAssertTrue(RoomWorkspaceLayout.keepsRoomList(size: size), "\(size)")
            XCTAssertTrue(RoomWorkspaceLayout.usesInspector(
                size: CGSize(width: size.width - 250, height: 600), accessibilityText: false), "\(size)")
        }
        // Upright iPads, a half window, and the widest phone on its side.
        for size in [CGSize(width: 744, height: 1080), CGSize(width: 1024, height: 1310),
                     CGSize(width: 678, height: 970), CGSize(width: 956, height: 400)] {
            XCTAssertFalse(RoomWorkspaceLayout.keepsRoomList(size: size), "\(size)")
        }
    }

    func testRoomFocusAndMembershipAreSeparate() {
        let session = RoomCanvasSessionStore()
        session.select(Room(name: "Bedroom", lightIDs: ["a", "b", "c"]), devices: lights("a", "b", "c"))
        session.chooseLight("a", extending: false)
        XCTAssertEqual(session.target, .lights(["a"]))
        session.chooseLight("c", extending: true)
        XCTAssertEqual(session.target, .lights(["a", "c"]))
        session.chooseLight("b", extending: false)
        XCTAssertEqual(session.target, .lights(["b"]))
        session.chooseLight("b", extending: true)
        XCTAssertEqual(session.target, .lights([]))
        session.targetWholeRoom()
        session.chooseLight("c", extending: true)
        XCTAssertEqual(session.target, .lights(["c"]))
        session.beginSelecting()
        session.chooseLight("a", extending: false)
        XCTAssertEqual(session.target, .lights(["a", "c"]))
    }

    func testExplicitCheckboxEditsAddAndRemove() {
        let session = RoomCanvasSessionStore()
        session.select(Room(name: "Bedroom", lightIDs: ["a", "b"]), devices: lights("a", "b"))
        session.selectNone()
        session.tapLight("a", focuses: false)
        session.tapLight("b", focuses: false)
        XCTAssertEqual(session.target, .lights(["a", "b"]))
        session.tapLight("a", focuses: false)
        XCTAssertEqual(session.target, .lights(["b"]))
    }

    // MARK: LD-09

    func testNoneStaysNoneThroughEveryStep() async throws {
        let rig = LightRig()
        let light = try await rig.addLIFX("Lamp")
        let room = try rig.room("Bedroom", [light])
        let session = RoomCanvasSessionStore()
        session.select(room, devices: rig.manager.devices)
        XCTAssertEqual(session.target, .wholeRoom)

        session.selectNone()
        session.reconcile(rooms: rig.manager.rooms, devices: rig.manager.devices)
        XCTAssertEqual(session.target, .lights([]), "A refresh doesn't turn None into All")
        let ids = session.target.deviceIDs(in: session.availableIDs)
        XCTAssertTrue(ids.isEmpty)
        XCTAssertEqual(session.target.title(names: [:], available: session.availableIDs), "No lights selected")

        rig.manager.setPower(deviceIDs: ids, on: false)
        rig.manager.setBrightness(deviceIDs: ids, value: 0.1)
        XCTAssertNil(rig.manager.startLookPreview(LightingCatalog.themes[0], deviceIDs: ids, in: .room(room.id)))
        rig.manager.applyTheme(LightingCatalog.themes[0], deviceIDs: ids, in: .room(room.id))
        let look = LightingScene(name: "Evening", snapshots: [light.id: DeviceSnapshot(isOn: true, brightness: 0.4, hue: 0, saturation: 0)])
        rig.manager.applyLook(look, deviceIDs: ids)
        try await rig.quiet()
        XCTAssertTrue(rig.lifx.log.isEmpty, "\(rig.lifx.log)")
        XCTAssertTrue(light.isOn)
    }

    func testAWholeRoomControlNamesItsScopeAndPicksUpLateLights() {
        let session = RoomCanvasSessionStore()
        let room = Room(name: "Bedroom", lightIDs: ["a", "b"])
        session.select(room, devices: lights("a"))
        XCTAssertEqual(session.target.title(names: [:], available: session.availableIDs), "Whole room \u{00B7} 1 light")
        session.reconcile(rooms: [room], devices: lights("a", "b"))
        XCTAssertEqual(session.selectedFixtureIDs, ["a", "b"])
        XCTAssertEqual(session.target.title(names: [:], available: session.availableIDs), "Whole room \u{00B7} 2 lights")
        session.selectedFixtureIDs = ["a", "b"]
        XCTAssertEqual(session.target.title(names: [:], available: ["a", "b", "c"]), "2 of 3 lights")
    }

    // MARK: LD-08

    func testAnOutsideChangeOffersBothAnswersForExactlyThatLight() async throws {
        let rig = LightRig()
        let lamp = try await rig.addLIFX("Lamp", brightness: 0.3), other = try await rig.addLIFX("Shelf")
        rig.lifx.setReported(lamp.backendID, color: LightRig.hsbk(brightness: 0.8), isOn: true, label: "Lamp")
        rig.lifx.report(lamp.backendID)
        try await rig.settle()
        XCTAssertEqual(RoomCanvasStatus.resolve(lamp, manager: rig.manager), .changedElsewhere)
        XCTAssertEqual(rig.manager.externalChanges(in: [lamp.id, other.id]).map(\.deviceID), [lamp.id])

        rig.manager.overrideExternalChange(deviceIDs: [lamp.id])
        try await rig.quiet()
        XCTAssertEqual(rig.lifx.lights, [lamp.backendID])
        XCTAssertEqual(lamp.brightness, 0.3, accuracy: 0.01)
    }

    func testRoomStatusIsItsOwnSheet() {
        let session = RoomCanvasSessionStore()
        session.present(.roomStatus)
        XCTAssertEqual(session.presentedSheet, .roomStatus)
    }
}
