import SwiftUI
import XCTest
@testable import LumenDesk

/// What the app may say about a light. "Confirmed" needs a reading from the
/// light that shows what was last asked of it. (LD-10, LD-11, LD-12)
@MainActor
final class CommandTruthTests: XCTestCase {
    private func status(_ light: LightDevice, _ rig: LightRig) -> RoomCanvasStatus {
        RoomCanvasStatus.resolve(light, manager: rig.manager)
    }

    // MARK: LD-10

    func testNothingIsConfirmedWithoutAReading() async throws {
        let rig = LightRig()
        XCTAssertEqual(RoomCanvasStatus.resolve([], manager: rig.manager), .noLights)
        XCTAssertEqual(RoomStatusSummary(lights: [], manager: rig.manager).title, "No lights")

        // Discovery finds an address. It says nothing about the light's state.
        rig.manager.lifxDiscovered(macHex: "aabbccddeeff", address: "192.0.2.9")
        try await rig.settle()
        let found = try XCTUnwrap(rig.manager.devices.first)
        XCTAssertEqual(status(found, rig), .waiting)
        XCTAssertNil(rig.manager.lastReportedState(for: found.id))
    }

    func testAMatchingReplyConfirmsAndAMismatchedOneDoesNot() async throws {
        let rig = LightRig()
        let light = try await rig.addLIFX("Bedside", brightness: 0.55, answering: false)
        XCTAssertEqual(status(light, rig), .confirmed)

        rig.manager.setBrightness(deviceIDs: [light.id], value: 0.3)
        XCTAssertEqual(status(light, rig), .pending, "Asked for and not answered yet")
        try await rig.waitUntil("the send") { !rig.lifx.log.isEmpty }

        // A stale reply from before the change took.
        rig.lifx.report(light.backendID)
        try await rig.settle()
        XCTAssertNotEqual(status(light, rig), .confirmed)

        rig.lifx.setReported(light.backendID, color: LightRig.hsbk(brightness: 0.3), isOn: true, label: "Bedside")
        rig.lifx.report(light.backendID)
        try await rig.waitUntil("confirmation") { status(light, rig) == .confirmed }
        XCTAssertEqual(rig.manager.lastReportedState(for: light.id)?.brightness ?? 0, 0.3, accuracy: 0.01)
    }

    func testAReplyThatBeatsTheCommandOutOfTheDoorDoesNotConfirmIt() async throws {
        let rig = LightRig()
        let light = try await rig.addLIFX("Bedside", brightness: 0.55, answering: false)
        rig.manager.setPower(deviceIDs: [light.id], on: true)
        XCTAssertTrue(rig.lifx.log.isEmpty, "Still queued")
        // It was already on, so this matches, but nothing has been sent.
        XCTAssertFalse(rig.manager.reportedStateMatchesExpectation(
            deviceID: light.id, isOn: true, brightness: 0.55, red: 1, green: 1, blue: 1, kelvin: 3_500))
    }

    func testSilenceEndsAsNeedsAttentionAndALateReplyIsJudgedOnWhatItSays() async throws {
        let rig = LightRig()
        let light = try await rig.addLIFX("Bedside", brightness: 0.55, answering: false)
        rig.manager.setBrightness(deviceIDs: [light.id], value: 0.3)
        try await rig.waitUntil("the timeout") { rig.manager.commandState(for: light.id).lifecycle == .timedOut }
        XCTAssertEqual(status(light, rig), .needsAttention)

        // It answers again, still at its old level: reachable is not done.
        rig.lifx.report(light.backendID)
        try await rig.settle()
        XCTAssertEqual(status(light, rig), .needsAttention)
        XCTAssertEqual(rig.manager.lastReportedState(for: light.id)?.brightness ?? 0, 0.55, accuracy: 0.01)

        rig.lifx.setReported(light.backendID, color: LightRig.hsbk(brightness: 0.3), isOn: true, label: "Bedside")
        rig.lifx.report(light.backendID)
        try await rig.settle()
        XCTAssertEqual(status(light, rig), .confirmed)
    }

    func testACancelledSendIsNotConfirmed() async throws {
        let rig = LightRig()
        let light = try await rig.addLIFX("Bedside", answering: false)
        rig.manager.setPower(deviceIDs: [light.id], on: false)
        rig.manager.commandCoordinator.cancel(deviceIDs: [light.id])
        XCTAssertEqual(status(light, rig), .waiting)
        try await rig.quiet()
        XCTAssertTrue(rig.lifx.log.isEmpty)
        XCTAssertEqual(status(light, rig), .waiting)
    }

    func testALayoutTheLightCannotReportStaysSentThroughStatusReplies() async throws {
        let rig = LightRig()
        let light = try await rig.addGovee("Strip", sku: "H619A")
        rig.manager.applySegments(light, state: rig.manager.segmentState(for: light))
        try await rig.waitUntil("the send to settle") { rig.manager.commandState(for: light.id).lifecycle == .sent }
        XCTAssertEqual(status(light, rig), .sent)

        rig.manager.goveeDidUpdate(deviceID: light.backendID, isOn: true, brightness: 50, r: 255, g: 255, b: 255, kelvin: 0)
        try await rig.settle()
        XCTAssertEqual(status(light, rig), .sent, "Power and level came back. The layout did not.")
        XCTAssertEqual(RoomCanvasStatus.sent.title, "Sent, not confirmed")
    }

    func testMixedRoomsCountEachStateSeparately() async throws {
        let rig = LightRig()
        let good = try await rig.addLIFX("Lamp")
        let lost = try await rig.addLIFX("Bedside")
        let strip = try await rig.addGovee("Strip", sku: "H619A")
        lost.isStale = true
        rig.manager.applySegments(strip, state: rig.manager.segmentState(for: strip))
        try await rig.waitUntil("the send to settle") { status(strip, rig) == .sent }

        let summary = RoomStatusSummary(lights: [good, lost, strip], manager: rig.manager)
        XCTAssertEqual(summary.status, .needsAttention)
        XCTAssertEqual(summary.title, "1 needs attention \u{00B7} 1 sent, not confirmed \u{00B7} 1 confirmed")
        XCTAssertEqual(summary.respondingText, "2 of 3 responding")
        XCTAssertEqual(RoomStatusSummary(lights: [good], manager: rig.manager).title, "Confirmed")
    }

    // MARK: LD-11

    func testRetryGoesOnlyToTheLightThatFailed() async throws {
        let rig = LightRig()
        let lights = [try await rig.addLIFX("Lamp"), try await rig.addLIFX("Shelf"),
                      try await rig.addLIFX("Bedside", answering: false)]
        let bedside = lights[2]
        rig.manager.setBrightness(deviceIDs: Set(lights.map(\.id)), value: 0.3)
        try await rig.waitUntil("Bedside to fail") { rig.manager.commandState(for: bedside.id).phase == .failed }
        XCTAssertEqual(rig.manager.retryableDeviceIDs(in: Set(lights.map(\.id))), [bedside.id])
        rig.lifx.clear()

        // Checking the connection asks; it does not send the change again.
        rig.lifx.answering.insert(bedside.backendID)
        rig.manager.checkConnection(bedside)
        try await rig.waitUntil("an answer") { !rig.manager.commandPendingIDs.contains(bedside.id) }
        XCTAssertTrue(rig.lifx.log.isEmpty)
        XCTAssertEqual(status(bedside, rig), .needsAttention, "It answered, still at the old level")
        XCTAssertEqual(rig.manager.lastReportedState(for: bedside.id)?.brightness ?? 0, 0.55, accuracy: 0.01)

        XCTAssertEqual(rig.manager.retryFailedChanges(deviceIDs: Set(lights.map(\.id))), [bedside.id])
        try await rig.waitUntil("confirmation") { status(bedside, rig) == .confirmed }
        XCTAssertEqual(rig.lifx.lights, [bedside.backendID])
        XCTAssertEqual(rig.manager.lastReportedState(for: bedside.id)?.brightness ?? 0, 0.3, accuracy: 0.01)
        XCTAssertTrue(rig.manager.retryableDeviceIDs(in: [bedside.id]).isEmpty)
    }

    func testAnOfflineRoomRetriesOnlyItsOwnLights() async throws {
        let rig = LightRig()
        let bedside = try await rig.addLIFX("Bedside", answering: false)
        let sofa = try await rig.addLIFX("Sofa", answering: false)
        let bedroom = try rig.room("Bedroom", [bedside])
        _ = try rig.room("Lounge", [sofa])
        rig.manager.setPower(deviceIDs: [bedside.id, sofa.id], on: false)
        try await rig.waitUntil("both to fail") {
            rig.manager.retryableDeviceIDs(in: [bedside.id, sofa.id]) == [bedside.id, sofa.id]
        }
        XCTAssertEqual(OfflineBanner.retryable(in: bedroom, manager: rig.manager), [bedside.id])
    }

    /// The light reports its old self between the failure and Retry. What goes
    /// out again is what was asked for, not a blend of the two.
    func testRetrySendsWhatWasAskedForAfterTheLightReportsItsOldState() async throws {
        let rig = LightRig()
        let light = try await rig.addLIFX("Bedside", brightness: 0.55, answering: false)
        light.brightness = 0.3
        light.color = Color(red: 1, green: 0, blue: 0)
        rig.manager.sendColor(light, color: light.color)
        rig.manager.sendBrightness(light, value: 0.3)
        try await rig.waitUntil("the failure") { rig.manager.commandState(for: light.id).phase == .failed }

        rig.lifx.report(light.backendID)
        try await rig.settle()
        XCTAssertEqual(light.brightness, 0.55, accuracy: 0.01, "It says so itself, and the app shows it")
        rig.lifx.clear()

        rig.manager.retryFailedChanges(deviceIDs: [light.id])
        try await rig.waitUntil("both parts") { rig.lifx.log.count >= 2 }
        for command in rig.lifx.commands(to: light.backendID) {
            guard case .color(let sent) = command else { return XCTFail("\(command)") }
            XCTAssertEqual(Double(sent.brightness) / 65_535, 0.3, accuracy: 0.01)
            XCTAssertEqual(sent.saturation, 65_535, "Still red")
        }
    }

    /// A layout that never took reads back as the old one, every time. Two old
    /// readings that agree with each other are not a confirmation.
    func testALunaLayoutIsConfirmedOnlyByTheZonesThatWereAskedFor() async throws {
        let rig = LightRig()
        let luna = try await rig.addLIFX("Luna", productID: 219)
        func zones(hue: UInt16) -> [LIFXHSBK] {
            Array(repeating: LIFXHSBK(hue: hue, saturation: 65_535, brightness: 40_000, kelvin: 3_500), count: 64)
        }
        func report(_ colors: [LIFXHSBK]) async throws {
            rig.manager.lifxDidUpdateMatrix(macHex: luna.backendID, productID: 219, width: 8, height: 8, colors: colors)
            try await rig.settle()
        }
        try await report(zones(hue: 0))
        let asked = LIFXMatrixState(productID: 219, width: 8, height: 8,
                                    colors: zones(hue: 30_000).map(LIFXMatrixColor.init), isActive: true)
        rig.manager.applyLIFXMatrix(luna, state: asked)
        try await rig.waitUntil("the send to settle") { rig.manager.commandState(for: luna.id).lifecycle == .sent }

        for _ in 0..<3 {
            try await report(zones(hue: 0))
            XCTAssertEqual(rig.manager.commandState(for: luna.id).lifecycle, .sent, "It still shows the old zones")
        }
        try await report(zones(hue: 30_000))
        XCTAssertEqual(rig.manager.commandState(for: luna.id).lifecycle, .confirmed)
    }

    // MARK: LD-12

    func testAnOfflineRelaunchKeepsEveryLightInItsPlaceAndCountsTheOneThatReturns() async throws {
        let rig = LightRig()
        let lamp = try await rig.addLIFX("Lamp"), bedside = try await rig.addLIFX("Bedside")
        let room = try rig.room("Bedroom", [lamp, bedside])
        rig.manager.setPlanAnchor(PlanAnchor(x: 0.2, y: 0.8), for: bedside.id, in: room.id)

        let next = rig.relaunched()
        let saved = try XCTUnwrap(next.manager.rooms.first)
        let missing = next.manager.missingFixtures(in: saved)
        XCTAssertEqual(missing.map(\.name).sorted(), ["Bedside", "Lamp"])
        XCTAssertTrue(missing.allSatisfy { $0.lastSeen != nil })
        XCTAssertEqual(saved.anchor(for: bedside.id), PlanAnchor(x: 0.2, y: 0.8))
        let lampPlace = saved.anchor(for: lamp.id)
        XCTAssertEqual(RoomStatusSummary(lights: [], missing: missing, manager: next.manager).respondingText, "0 of 2 responding")

        let back = try await next.addLIFX("Bedside")
        let stillMissing = next.manager.missingFixtures(in: saved)
        XCTAssertEqual(stillMissing.map(\.name), ["Lamp"])
        let summary = RoomStatusSummary(lights: [back], missing: stillMissing, manager: next.manager)
        XCTAssertEqual(summary.respondingText, "1 of 2 responding")
        XCTAssertEqual(saved.anchor(for: lamp.id), lampPlace, "Nobody moves as lights come back")
    }

    func testAMissingLightIsLookedForThenNotFound() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let looking = MissingFixture(id: "lifx:1", name: "Lamp", lastSeen: now.addingTimeInterval(-7_200), isStillLooking: true)
        XCTAssertEqual(looking.status, .waiting)
        XCTAssertEqual(looking.detail(now: now), "Looking for it \u{00B7} last seen 2 hours ago")
        let gone = MissingFixture(id: "lifx:1", name: "Lamp", lastSeen: nil, isStillLooking: false)
        XCTAssertEqual(gone.status, .needsAttention)
        XCTAssertEqual(gone.detail(now: now), "Not found")
    }
}
