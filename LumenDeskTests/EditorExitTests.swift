import SwiftUI
import XCTest
@testable import LumenDesk

/// Leaving a painter: Back, Next, a swipe and a closed window all go through
/// the same exit, and none of them is Apply. (LD-13, LD-15)
@MainActor
final class EditorExitTests: XCTestCase {
    /// Stores a layout in its own memory.
    private let strip = "H619A"
    /// Cannot store one, so LumenDesk holds it on the light.
    private let curtain = "H70B1"

    private func painted(_ hex: UInt, like state: GoveeSegmentState) -> GoveeSegmentState {
        var next = state
        for index in next.colors.indices { next.colors[index] = GoveeSegmentColor(hex: hex) }
        return next
    }

    func testTheSkusUsedHereAreOneOfEachKind() throws {
        XCTAssertEqual(GoveeSegmentProfile.detect(sku: curtain)?.appliesViaStream, true)
        XCTAssertNotEqual(GoveeSegmentProfile.detect(sku: strip)?.appliesViaStream, true)
    }

    func testLeavingWithoutApplyingSendsNothingAndHoldsNothing() async throws {
        for sku in [strip, curtain] {
            let rig = LightRig()
            let light = try await rig.addGovee("Desk", sku: sku)
            let draft = painted(0xFF0000, like: rig.manager.segmentState(for: light))

            rig.manager.storeSegmentDraft(draft, for: light)
            rig.manager.closeSegmentStudio(for: light, draft: draft)
            try await rig.quiet()

            XCTAssertTrue(rig.govee.log.isEmpty, "\(sku): \(rig.govee.log)")
            XCTAssertFalse(rig.manager.streamHoldIDs.contains(light.id), sku)
            XCTAssertNil(rig.manager.activeSegmentState(for: light.id), sku)
            XCTAssertEqual(rig.manager.segmentDraft(for: light)?.colors, draft.colors, "\(sku): the draft waits for next time")

            // The thirty-second keepalive must not install it later either.
            rig.manager.reassertStreamHoldIfNeeded(light)
            XCTAssertTrue(rig.govee.log.isEmpty, sku)
        }
    }

    func testADraftSurvivesRelaunchAndIsStillNotOnTheLight() async throws {
        let rig = LightRig()
        let light = try await rig.addGovee("Desk", sku: curtain)
        let draft = painted(0x00FF00, like: rig.manager.segmentState(for: light))
        rig.manager.closeSegmentStudio(for: light, draft: draft)

        let next = rig.relaunched()
        let again = try await next.addGovee("Desk", sku: curtain)
        try await next.quiet()
        XCTAssertEqual(next.manager.segmentDraft(for: again)?.colors, draft.colors)
        XCTAssertFalse(next.govee.commands(to: LightRig.mac("Desk")).contains(.streamFrame))
        XCTAssertNil(next.manager.activeSegmentState(for: again.id))
    }

    func testEndingAPreviewTakesDownOnlyThatPreview() async throws {
        for sku in [strip, curtain] {
            let rig = LightRig()
            let light = try await rig.addGovee("Desk", sku: sku)
            let draft = painted(0xFF0000, like: rig.manager.segmentState(for: light))
            rig.manager.previewSegments(light, state: draft)
            XCTAssertEqual(rig.govee.commands(to: light.backendID), [.streamMode(true), .streamFrame], sku)
            rig.govee.clear()

            rig.manager.closeSegmentStudio(for: light, draft: draft)
            XCTAssertEqual(rig.govee.commands(to: light.backendID), [.streamMode(false)], "\(sku): back to what it showed")
            XCTAssertFalse(rig.manager.streamHoldIDs.contains(light.id), sku)
        }
    }

    func testApplyInstallsALayoutAndEditsAfterItStayADraft() async throws {
        for sku in [strip, curtain] {
            let rig = LightRig()
            let light = try await rig.addGovee("Desk", sku: sku)
            let applied = painted(0x0000FF, like: rig.manager.segmentState(for: light))
            rig.manager.applySegmentDraft(applied, to: light)
            try await rig.quiet()
            XCTAssertEqual(rig.manager.streamHoldIDs.contains(light.id), sku == curtain, sku)
            XCTAssertEqual(rig.manager.activeSegmentState(for: light.id)?.colors, applied.colors, sku)
            XCTAssertNil(rig.manager.segmentDraft(for: light), sku)
            rig.govee.clear()

            let later = painted(0xFF00FF, like: applied)
            rig.manager.closeSegmentStudio(for: light, draft: later)
            try await rig.quiet()
            XCTAssertTrue(rig.govee.log.isEmpty, "\(sku): \(rig.govee.log)")
            XCTAssertEqual(rig.manager.activeSegmentState(for: light.id)?.colors, applied.colors,
                           "\(sku): what was applied is still what it shows")
            XCTAssertEqual(rig.manager.segmentDraft(for: light)?.colors, later.colors, sku)
        }
    }

    func testAPreviewOverAHeldLayoutGoesBackToThatLayout() async throws {
        let rig = LightRig()
        let light = try await rig.addGovee("Curtain", sku: curtain)
        let applied = painted(0x0000FF, like: rig.manager.segmentState(for: light))
        rig.manager.applySegmentDraft(applied, to: light)
        try await rig.quiet()
        rig.govee.clear()

        let draft = painted(0xFF0000, like: applied)
        rig.manager.previewSegments(light, state: draft)
        rig.manager.closeSegmentStudio(for: light, draft: draft)
        XCTAssertEqual(rig.govee.commands(to: light.backendID), [.streamFrame, .streamFrame],
                       "One frame of preview, then the held layout; the overlay is never dropped")
        XCTAssertTrue(rig.manager.streamHoldIDs.contains(light.id), "A hold made by Apply survives")
        XCTAssertEqual(rig.manager.activeSegmentState(for: light.id)?.colors, applied.colors)
    }

    func testLeavingDuringAShowDoesNotDisturbTheShow() async throws {
        for sku in [strip, curtain] {
            let rig = LightRig()
            let light = try await rig.addGovee("Desk", sku: sku)
            let room = try rig.room("Office", [light])
            let draft = painted(0xFF0000, like: rig.manager.segmentState(for: light))
            rig.manager.previewSegments(light, state: draft)
            let effect = try XCTUnwrap(LightingCatalog.effects.first { $0.id != "music-pulse" && $0.style != .musicPulse })
            rig.manager.startEffect(effect, scope: .room(room.id))
            defer { rig.manager.stopAllEffects(restore: false) }
            try await rig.quiet()
            rig.govee.clear()

            rig.manager.closeSegmentStudio(for: light, draft: draft)
            XCTAssertFalse(rig.govee.commands(to: light.backendID).contains(.streamMode(false)),
                           "\(sku): the overlay belongs to the show now")
            XCTAssertNotNil(rig.manager.animatingEffect(for: light.id), sku)
        }
    }

    func testAPreviewNeverLightsALightThatIsOff() async throws {
        let rig = LightRig()
        let light = try await rig.addGovee("Desk", sku: strip, on: false)
        rig.manager.previewSegments(light, state: painted(0xFF0000, like: rig.manager.segmentState(for: light)))
        XCTAssertTrue(rig.govee.log.isEmpty)
        XCTAssertFalse(light.isOn)
    }

    func testDiscardDropsTheDraftAndNothingElse() async throws {
        let rig = LightRig()
        let light = try await rig.addGovee("Desk", sku: strip)
        let applied = painted(0x0000FF, like: rig.manager.segmentState(for: light))
        rig.manager.applySegmentDraft(applied, to: light)
        rig.manager.storeSegmentDraft(painted(0xFF0000, like: applied), for: light)
        try await rig.quiet()
        rig.govee.clear()

        rig.manager.discardSegmentDraft(for: light)
        XCTAssertNil(rig.manager.segmentDraft(for: light))
        XCTAssertEqual(rig.manager.segmentState(for: light).colors, applied.colors)
        XCTAssertTrue(rig.govee.log.isEmpty)
    }

    func testALunaDraftIsKeptPerLampAndOnlyApplySendsIt() async throws {
        let rig = LightRig()
        let luna = try await rig.addLIFX("Luna", productID: 219)
        XCTAssertTrue(luna.isLIFXLuna)
        let applied = LIFXMatrixState.demoLuna(brightness: 0.5)
        rig.manager.applyLIFXMatrixDraft(applied, to: luna)
        try await rig.quiet()
        rig.lifx.clear()

        var draft = applied
        draft.colors[draft.activeZoneIndices[0]].brightness = 1_000
        rig.manager.storeLIFXMatrixDraft(draft, for: luna)
        try await rig.quiet()
        XCTAssertTrue(rig.lifx.log.isEmpty)
        XCTAssertEqual(rig.manager.lifxMatrixDrafts[luna.id]?.colors, draft.colors)
        XCTAssertEqual(rig.manager.activeLIFXMatrixState(for: luna.id)?.colors, applied.colors)

        rig.manager.applyLIFXMatrixDraft(draft, to: luna)
        XCTAssertEqual(rig.lifx.commands(to: luna.backendID).filter { if case .matrix = $0 { return true }; return false }.count, 1)
        XCTAssertNil(rig.manager.lifxMatrixDrafts[luna.id])
    }
}
