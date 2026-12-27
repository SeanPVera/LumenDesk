import SQLite3
import SwiftUI
import XCTest
@testable import LumenDesk

/// Composing and saving Looks: who is in one, what is kept, and what happens
/// when the disk says no. (LD-16, LD-17, LD-18, LD-21, LD-25)
@MainActor
final class LookSavingTests: XCTestCase {
    private func snapshot(_ brightness: Double) -> DeviceSnapshot {
        DeviceSnapshot(isOn: true, brightness: brightness, hue: 0.1, saturation: 0.8)
    }

    // MARK: LD-25 · A full disk

    func testAFailedCreateLeavesNoLookAndOneRetryMakesExactlyOne() async throws {
        let rig = LightRig()
        let light = try await rig.addLIFX("Lamp")
        rig.manager.saveComposedLook(name: "Evening", snapshots: [light.id: snapshot(0.4)])
        let draftID = UUID()

        rig.store.isFull = true
        XCTAssertThrowsError(try rig.manager.commitComposedLook(name: "Reading", snapshots: [light.id: snapshot(0.9)], id: draftID)) {
            XCTAssertTrue($0.localizedDescription.hasPrefix("Not saved:"), $0.localizedDescription)
        }
        XCTAssertEqual(rig.manager.scenes.map(\.name), ["Evening"], "Nothing unsaved is shown as saved")
        XCTAssertEqual(rig.store.reopened().load().scenes.map(\.name), ["Evening"])

        // Trying again fails again, without collecting copies.
        XCTAssertThrowsError(try rig.manager.commitComposedLook(name: "Reading", snapshots: [light.id: snapshot(0.9)], id: draftID))
        rig.store.isFull = false
        try rig.manager.commitComposedLook(name: "Reading", snapshots: [light.id: snapshot(0.9)], id: draftID)
        // Pressed twice, it is still the one Look.
        try rig.manager.commitComposedLook(name: "Reading", snapshots: [light.id: snapshot(0.9)], id: draftID)

        let after = rig.relaunched().manager.scenes
        XCTAssertEqual(after.map(\.name), ["Evening", "Reading"])
        XCTAssertEqual(after.last?.id, draftID)
        XCTAssertEqual(after.last?.snapshots[light.id]?.brightness ?? 0, 0.9, accuracy: 0.001)
    }

    func testAFailedUpdateKeepsTheOldLookAndMakesNoRevision() async throws {
        let rig = LightRig()
        let light = try await rig.addLIFX("Lamp")
        let look = try XCTUnwrap(rig.manager.saveComposedLook(name: "Evening", snapshots: [light.id: snapshot(0.4)]))

        rig.store.isFull = true
        XCTAssertThrowsError(try rig.manager.commitComposedLook(name: "Late", snapshots: [light.id: snapshot(0.1)], replacing: look.id))
        XCTAssertEqual(rig.manager.scenes, [look])
        XCTAssertTrue(rig.manager.revisions(for: look.id).isEmpty, "No version history for a change that never landed")
        XCTAssertEqual(rig.store.reopened().load().scenes.first?.snapshots, look.snapshots)

        rig.store.isFull = false
        try rig.manager.commitComposedLook(name: "Late", snapshots: [light.id: snapshot(0.1)], replacing: look.id)
        let next = rig.relaunched().manager
        XCTAssertEqual(next.scenes.map(\.name), ["Late"])
        XCTAssertEqual(next.revisions(for: look.id).map(\.name), ["Evening"])
    }

    func testAFailedDuplicateSaysSoAndMakesNoCopy() async throws {
        let rig = LightRig()
        let light = try await rig.addLIFX("Lamp")
        let look = try XCTUnwrap(rig.manager.saveComposedLook(name: "Evening", snapshots: [light.id: snapshot(0.4)]))
        rig.store.isFull = true
        XCTAssertNil(rig.manager.duplicateLook(look.id))
        XCTAssertNotNil(rig.manager.commandError)
        XCTAssertEqual(rig.manager.scenes.count, 1)
        rig.store.isFull = false
        XCTAssertNotNil(rig.manager.duplicateLook(look.id))
        XCTAssertEqual(rig.relaunched().manager.scenes.map(\.name), ["Evening", "Evening copy"])
    }

    func testAnUnsavableDraftCanLeaveAsAFile() async throws {
        let rig = LightRig()
        let light = try await rig.addLIFX("Lamp")
        rig.store.isFull = true
        let draft = LightingScene(name: "Reading", snapshots: [light.id: snapshot(0.9)])
        let data = try rig.manager.exportData(including: draft)
        XCTAssertTrue(rig.manager.scenes.isEmpty)

        let other = LightRig()
        XCTAssertTrue(other.manager.importRoomsData(data, fileName: "Reading backup.json"))
        XCTAssertEqual(other.relaunched().manager.scenes.map(\.name), ["Reading"])
    }

    func testARealDatabaseThatRefusesTheWriteKeepsWhatItHad() throws {
        let url = temporaryPersistenceFileURL()
        let store = PersistenceStore(fileURL: url)
        var state = PersistedApplicationState()
        state.scenes = [LightingScene(name: "Evening", snapshots: ["lifx:1": snapshot(0.4)])]
        try store.save(state)

        // A trigger stands in for the disk filling up part-way through: rooms
        // are written, then the Looks are refused inside the same transaction.
        var other: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path, &other), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(other, "CREATE TRIGGER full BEFORE INSERT ON looks BEGIN SELECT RAISE(ABORT, 'disk full'); END", nil, nil, nil), SQLITE_OK)
        var next = state
        next.rooms = [Room(name: "Half written")]
        next.scenes.append(LightingScene(name: "Reading", snapshots: ["lifx:1": snapshot(0.9)]))
        XCTAssertThrowsError(try store.save(next))
        let kept = PersistenceStore(fileURL: url).load()
        XCTAssertEqual(kept.scenes.map(\.name), ["Evening"])
        XCTAssertTrue(kept.rooms.isEmpty, "All of it or none of it")

        XCTAssertEqual(sqlite3_exec(other, "DROP TRIGGER full", nil, nil, nil), SQLITE_OK)
        sqlite3_close(other)
        try store.save(next)
        XCTAssertEqual(PersistenceStore(fileURL: url).load().scenes.map(\.name), ["Evening", "Reading"])
    }

    // MARK: LD-17 · Who is in it

    private func twoRooms() async throws -> (rig: LightRig, bedroom: Room, bedside: LightDevice, hall: LightDevice) {
        let rig = LightRig()
        let bedside = try await rig.addLIFX("Bedside"), hall = try await rig.addLIFX("Hall")
        let bedroom = try rig.room("Bedroom", [bedside])
        try rig.room("Hallway", [hall])
        return (rig, bedroom, bedside, hall)
    }

    func testEditingAMultiRoomLookAsThisRoomSendsNothingElsewhereAndKeepsTheRest() async throws {
        let (rig, bedroom, bedside, hall) = try await twoRooms()
        let look = try XCTUnwrap(rig.manager.saveComposedLook(
            name: "Whole flat", snapshots: [bedside.id: snapshot(0.4), hall.id: snapshot(0.6)]))
        var draft = LookComposition(editing: look, lights: [bedside, hall], roomLightIDs: Set(bedroom.lightIDs))
        XCTAssertEqual(draft.scope, .allRooms, "It opens aimed at every room it was saved for")
        XCTAssertEqual(draft.activeIDs, [bedside.id, hall.id])

        draft.scope = .thisRoom
        draft.rows[0].level = 0.9
        XCTAssertEqual(draft.activeRows.map(\.id), [bedside.id])
        XCTAssertEqual(draft.keptCount, 1)
        rig.manager.previewComposedLook(draft.previewSnapshots(kelvins: [:]), owner: .composer(UUID()))
        try await rig.quiet()
        XCTAssertEqual(rig.lifx.lights, [bedside.backendID], "The hall gets nothing")

        let saved = try rig.manager.commitComposedLook(name: look.name, snapshots: draft.savedSnapshots(kelvins: [:]), replacing: look.id)
        XCTAssertEqual(saved.snapshots[hall.id], look.snapshots[hall.id], "Its part of the Look is kept as it was")
        XCTAssertEqual(saved.snapshots[bedside.id]?.brightness ?? 0, 0.9, accuracy: 0.001)
    }

    func testARoomCanBeTakenOutOfAMultiRoomLook() async throws {
        let (rig, bedroom, bedside, hall) = try await twoRooms()
        let look = try XCTUnwrap(rig.manager.saveComposedLook(
            name: "Whole flat", snapshots: [bedside.id: snapshot(0.4), hall.id: snapshot(0.6)]))
        var draft = LookComposition(editing: look, lights: [bedside, hall], roomLightIDs: Set(bedroom.lightIDs))
        draft.scope = .thisRoom
        draft.rows[0].included = false
        XCTAssertTrue(draft.canSave)
        XCTAssertEqual(Set(draft.savedSnapshots(kelvins: [:]).keys), [hall.id])
        draft.name = "  "
        XCTAssertFalse(draft.canSave)
    }

    func testANewLookReachesAnotherRoomOnlyWhenThatLightIsIncluded() async throws {
        let (_, bedroom, bedside, hall) = try await twoRooms()
        var draft = LookComposition(palette: ComposerPalette.choices.first, lights: [bedside, hall],
                                    roomLightIDs: Set(bedroom.lightIDs), included: [bedside.id, hall.id])
        XCTAssertEqual(draft.activeIDs, [bedside.id])
        draft.scope = .allRooms
        XCTAssertEqual(draft.activeIDs, [bedside.id], "Widening the scope includes nobody by itself")
        draft.rows[1].included = true
        XCTAssertEqual(Set(draft.previewSnapshots(kelvins: [:]).keys), [bedside.id, hall.id])
        XCTAssertEqual(Set(draft.savedSnapshots(kelvins: [:]).keys), [bedside.id, hall.id])
        draft.scope = .thisRoom
        XCTAssertEqual(draft.leftOut.map(\.id), [hall.id], "Named as left out, not silently dropped")
        XCTAssertEqual(Set(draft.savedSnapshots(kelvins: [:]).keys), [bedside.id])
    }

    func testAnExplicitNoneComposesWithNobodyIncluded() async throws {
        let (_, bedroom, bedside, _) = try await twoRooms()
        let none = LookComposition(palette: ComposerPalette.choices.first, lights: [bedside], roomLightIDs: Set(bedroom.lightIDs),
                                   included: RoomTarget.lights([]).deviceIDs(in: bedroom.lightIDs))
        XCTAssertTrue(none.activeRows.isEmpty)
        XCTAssertFalse(none.canSave)
        XCTAssertTrue(none.previewSnapshots(kelvins: [:]).isEmpty)
    }

    // MARK: LD-18 · Off stays off

    func testRecolouringALightThatIsOffKeepsItOffThroughPreviewSaveAndRecall() async throws {
        let rig = LightRig()
        let lamp = try await rig.addLIFX("Lamp"), bedside = try await rig.addLIFX("Bedside", on: false)
        let room = try rig.room("Bedroom", [lamp, bedside])
        var draft = LookComposition(palette: ComposerPalette.choices.first, lights: [lamp, bedside],
                                    roomLightIDs: Set(room.lightIDs), included: Set(room.lightIDs))
        let index = try XCTUnwrap(draft.rows.firstIndex { $0.id == bedside.id })
        XCTAssertFalse(draft.rows[index].isOn, "Composing doesn't decide to switch it on")
        draft.rows[index].rgb = 0x00FF00
        draft.pick(try XCTUnwrap(ComposerPalette.choices.last))
        XCTAssertFalse(draft.rows[index].isOn)

        let id = rig.manager.previewComposedLook(draft.previewSnapshots(kelvins: [:]), owner: .composer(UUID()))
        XCTAssertNotNil(id)
        try await rig.quiet()
        XCTAssertFalse(bedside.isOn)
        XCTAssertFalse(rig.lifx.commands(to: bedside.backendID).contains(.power(true)))
        rig.manager.stopSceneRehearsal(restore: true)

        try rig.manager.commitComposedLook(name: "Night", snapshots: draft.savedSnapshots(kelvins: [:]))
        let look = try XCTUnwrap(rig.relaunched().manager.scenes.first)
        XCTAssertEqual(look.snapshots[bedside.id]?.isOn, false)
        try await rig.quiet()
        rig.lifx.clear()
        rig.manager.applyLook(look, deviceIDs: Set(room.lightIDs))
        try await rig.quiet()
        XCTAssertFalse(bedside.isOn)
        XCTAssertFalse(rig.lifx.commands(to: bedside.backendID).contains(.power(true)))

        draft.rows[index].isOn = true
        XCTAssertEqual(draft.savedSnapshots(kelvins: [:])[bedside.id]?.isOn, true, "Switching it on is its own choice")
    }

    func testALayoutIsKeptUntilThePersonAgreesToFlattenIt() {
        var segments = GoveeSegmentState(colors: [GoveeSegmentColor(hex: 0xFF0000), GoveeSegmentColor(hex: 0x0000FF)])
        segments.isActive = true
        let strip = LightDevice(id: "govee:strip", brand: .govee, backendID: "strip", name: "Strip", address: "192.0.2.4")
        let look = LightingScene(name: "Evening", snapshots: [
            strip.id: DeviceSnapshot(isOn: true, brightness: 0.4, hue: 0, saturation: 1, segments: segments)
        ])
        var draft = LookComposition(editing: look, lights: [strip], roomLightIDs: [strip.id])
        XCTAssertTrue(draft.rows[0].keepsLayout)
        draft.pick(ComposerPalette.choices[3])
        draft.rows[0].isOn = false
        draft.rows[0].level = 0.8
        let kept = draft.savedSnapshots(kelvins: [:])[strip.id]
        XCTAssertEqual(kept?.segments, segments)
        XCTAssertEqual(kept?.isOn, false)
        XCTAssertEqual(kept?.brightness ?? 0, 0.8, accuracy: 0.001)

        draft.rows[0].replacesLayout = true
        draft.rows[0].rgb = 0x00FF00
        XCTAssertNil(draft.savedSnapshots(kelvins: [:])[strip.id]?.segments)
        draft.rows[0].replacesLayout = false
        XCTAssertEqual(draft.savedSnapshots(kelvins: [:])[strip.id]?.segments, segments, "And it can be taken back")
    }

    // MARK: LD-21 · Palettes

    func testEveryCatalogueThemeIsOfferedAndTheListIsNotFixed() {
        let offered = Set(ComposerPaletteBrowser.matches("").flatMap(\.palettes).map(\.id))
        XCTAssertEqual(offered, Set(ComposerPalette.choices.map(\.id)))
        XCTAssertTrue(offered.isSuperset(of: LightingCatalog.themes.map(\.id)))
        XCTAssertEqual(ComposerPalette.quickPicks.count, 14)
        let last = ComposerPalette.choices.last!
        XCTAssertTrue(ComposerPaletteBrowser.matches(last.name).flatMap(\.palettes).contains { $0.id == last.id })
        XCTAssertTrue(ComposerPaletteBrowser.matches("no such palette").isEmpty)
    }

    func testPickingTheLastPaletteWithPreviewOffSendsNothingAndRevertUndoesAllOfIt() async throws {
        let rig = LightRig()
        let light = try await rig.addLIFX("Lamp")
        let room = try rig.room("Bedroom", [light])
        let opening = LookComposition(palette: ComposerPalette.choices.first, lights: [light],
                                      roomLightIDs: Set(room.lightIDs), included: Set(room.lightIDs))
        var draft = opening
        let last = try XCTUnwrap(ComposerPalette.choices.last)
        draft.pick(last)
        XCTAssertEqual(draft.paletteID, last.id)
        XCTAssertEqual(draft.name, last.name, "An untouched name follows the palette")
        XCTAssertTrue(draft.hasChanges)
        try await rig.quiet()
        XCTAssertTrue(rig.lifx.log.isEmpty)
        XCTAssertNil(rig.manager.lookPreview)

        draft.revert()
        XCTAssertEqual(draft, opening)
        XCTAssertFalse(draft.hasChanges)

        draft.name = "Mine"
        draft.pick(last)
        XCTAssertEqual(draft.name, "Mine", "A typed name is never replaced")
    }
}
