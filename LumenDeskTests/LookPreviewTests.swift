import SwiftUI
import XCTest
@testable import LumenDesk

/// A preview belongs to whoever started it, gives lights back once, and never
/// takes back a light somebody has since changed. (LD-19, LD-20)
@MainActor
final class LookPreviewTests: XCTestCase {
    private func look(_ brightness: Double) -> DeviceSnapshot {
        DeviceSnapshot(isOn: true, brightness: brightness, hue: 0.1, saturation: 0.8)
    }

    func testAManualChangeOutlivesThePreviewAndTheSheetThatCloses() async throws {
        let rig = LightRig()
        let bedside = try await rig.addLIFX("Bedside", brightness: 0.55), lamp = try await rig.addLIFX("Lamp", brightness: 0.55)
        let room = try rig.room("Bedroom", [bedside, lamp])
        let shelf = LookPreviewOwner.shelf(roomID: room.id)
        rig.manager.previewComposedLook([bedside.id: look(0.72), lamp.id: look(0.72)], owner: shelf)
        XCTAssertEqual(bedside.brightness, 0.72, accuracy: 0.001)

        rig.manager.setBrightness(deviceIDs: [bedside.id], value: 0.44)
        XCTAssertEqual(rig.manager.lookPreview?.shownIDs, [lamp.id])
        XCTAssertEqual(rig.manager.lookPreview?.supersededIDs, [bedside.id])

        // A composer that never previewed anything closes.
        rig.manager.endPreview(ownedBy: .composer(UUID()), restore: true)
        XCTAssertEqual(bedside.brightness, 0.44, accuracy: 0.001)
        XCTAssertEqual(lamp.brightness, 0.72, accuracy: 0.001, "The shelf's preview is still running")

        rig.manager.endPreview(ownedBy: shelf, restore: true)
        XCTAssertEqual(bedside.brightness, 0.44, accuracy: 0.001, "Not the 55% it opened at")
        XCTAssertEqual(lamp.brightness, 0.55, accuracy: 0.001, "Untouched lights still go back")
        try await rig.quiet()
        guard case .color(let sent)? = rig.lifx.commands(to: bedside.backendID).last(where: { if case .color = $0 { return true }; return false }) else {
            return XCTFail("Bedside was never sent a level")
        }
        XCTAssertEqual(Double(sent.brightness) / 65_535, 0.44, accuracy: 0.01, "44% is the last thing it was told")
    }

    func testARunningPreviewAsksBeforeItReachesAnotherLight() {
        var consent = PreviewConsent(opening: ["bed", "desk"])
        XCTAssertFalse(consent.mustAsk(about: ["bed"]))
        XCTAssertFalse(consent.mustAsk(about: ["bed", "desk"]))

        // The draft grows to take in another room while the preview runs.
        XCTAssertTrue(consent.mustAsk(about: ["bed", "hall"]))
        XCTAssertEqual(consent.heldBack(from: ["bed", "hall"]), ["hall"])
        consent.approve(["bed", "hall"])
        XCTAssertFalse(consent.mustAsk(about: ["bed", "hall"]))
        XCTAssertEqual(consent.allowed, ["bed", "desk", "hall"])

        // Agreeing to one light says nothing about the next.
        XCTAssertTrue(consent.mustAsk(about: ["hall", "porch"]))
        consent.decline()
        XCTAssertFalse(consent.mustAsk(about: ["hall", "porch"]), "No is asked for once")
        XCTAssertEqual(consent.heldBack(from: ["hall", "porch"]), ["porch"], "and it still means no")
    }

    func testKeepLeavesTheLightsAndUndoGoesBackToBefore() async throws {
        let rig = LightRig()
        let light = try await rig.addLIFX("Lamp", brightness: 0.55)
        rig.manager.previewComposedLook([light.id: look(0.72)], owner: .shelf(roomID: UUID()))
        rig.manager.stopSceneRehearsal(restore: false)
        XCTAssertNil(rig.manager.lookPreview)
        XCTAssertEqual(light.brightness, 0.72, accuracy: 0.001)
        XCTAssertTrue(rig.manager.canUndo)
        rig.manager.undo()
        XCTAssertEqual(light.brightness, 0.55, accuracy: 0.001)
    }

    func testUndoAfterAManualChangeSkipsTheAbandonedPreview() async throws {
        let rig = LightRig()
        let light = try await rig.addLIFX("Lamp", brightness: 0.55)
        rig.manager.previewComposedLook([light.id: look(0.72)], owner: .shelf(roomID: UUID()))
        rig.manager.setBrightness(deviceIDs: [light.id], value: 0.44)
        XCTAssertNil(rig.manager.lookPreview, "Its only light was taken over")
        rig.manager.undo()
        XCTAssertEqual(light.brightness, 0.55, accuracy: 0.001)
    }

    func testUpdatingAPreviewLeavesATakenLightAlone() async throws {
        let rig = LightRig()
        let a = try await rig.addLIFX("Lamp"), b = try await rig.addLIFX("Bedside")
        let owner = LookPreviewOwner.composer(UUID())
        let id = try XCTUnwrap(rig.manager.previewComposedLook([a.id: look(0.7), b.id: look(0.7)], owner: owner))
        rig.manager.setBrightness(deviceIDs: [a.id], value: 0.44)
        rig.manager.previewComposedLook([a.id: look(0.2), b.id: look(0.2)], updating: id, owner: owner)
        XCTAssertEqual(a.brightness, 0.44, accuracy: 0.001)
        XCTAssertEqual(b.brightness, 0.2, accuracy: 0.001)
    }

    // MARK: LD-20

    func testPreviewCountsForNoneOneAndTwoReachableLights() async throws {
        for reachable in 0...2 {
            let rig = LightRig()
            let lights = [try await rig.addLIFX("Lamp"), try await rig.addLIFX("Bedside")]
            for light in lights.dropFirst(reachable) { light.isStale = true }
            let ids = Set(lights.map(\.id))
            let eligibility = rig.manager.previewEligibility(for: ids)
            XCTAssertEqual(eligibility.eligible, reachable)
            let id = rig.manager.previewComposedLook(Dictionary(uniqueKeysWithValues: ids.map { ($0, look(0.3)) }),
                                                     owner: .composer(UUID()))
            guard reachable > 0 else {
                XCTAssertNil(id, "Preview stays off")
                XCTAssertNil(rig.manager.lookPreview)
                XCTAssertEqual(eligibility.reason,
                               "None of the 2 lights in this Look are answering, so there\u{2019}s nothing to preview on.")
                try await rig.quiet()
                XCTAssertTrue(rig.lifx.log.isEmpty)
                continue
            }
            XCTAssertNil(eligibility.reason)
            let sent = try XCTUnwrap(rig.manager.previewReport())
            XCTAssertEqual([sent.requested, sent.attempted, sent.skipped], [2, reachable, 2 - reachable])
            try await rig.waitUntil("confirmation") { rig.manager.previewReport()?.confirmed == reachable }
            XCTAssertEqual(rig.manager.previewReport()?.summary,
                           reachable == 2 ? "Shown on 2 of 2 lights \u{00B7} 2 confirmed"
                                          : "Shown on 1 of 2 lights \u{00B7} 1 confirmed \u{00B7} 1 skipped, not answering")
        }
    }

    func testEveryReasonForNoPreviewIsItsOwn() {
        XCTAssertEqual(LookPreviewEligibility(requested: 0, eligible: 0, notAnswering: 0, notFound: 0).reason,
                       "Include at least one light to preview.")
        XCTAssertEqual(LookPreviewEligibility(requested: 1, eligible: 0, notAnswering: 0, notFound: 1).reason,
                       "The light in this Look hasn\u{2019}t been found on the network yet.")
        XCTAssertNil(LookPreviewEligibility(requested: 3, eligible: 1, notAnswering: 1, notFound: 1).reason)
    }

    func testAConfirmedCountNeverIncludesALightThatDidNotAnswer() async throws {
        let rig = LightRig()
        let light = try await rig.addLIFX("Lamp", answering: false)
        rig.manager.previewComposedLook([light.id: look(0.3)], owner: .composer(UUID()))
        XCTAssertEqual(rig.manager.previewReport()?.summary, "Shown on 1 of 1 light \u{00B7} 1 not confirmed yet")
        try await rig.waitUntil("the timeout") { rig.manager.previewReport()?.failed == 1 }
        XCTAssertEqual(rig.manager.previewReport()?.confirmed, 0)
    }
}
