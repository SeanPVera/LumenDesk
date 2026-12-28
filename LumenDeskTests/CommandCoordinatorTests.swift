import SwiftUI
import XCTest
@testable import LumenDesk

final class CommandCoordinatorTests: XCTestCase {
    @MainActor
    func testCommandTransitionsFromQueuedToSendingToConfirmed() async {
        let coordinator = makeCoordinator()
        var sendCount = 0
        var refreshCount = 0

        coordinator.enqueue(
            deviceID: "light-1",
            coalescingKey: "power",
            summary: "Turning on",
            debounceNanoseconds: 0,
            send: { sendCount += 1 },
            refresh: { refreshCount += 1 },
            timedOut: { XCTFail("A confirmed command must not time out") }
        )

        XCTAssertEqual(coordinator.commandState(for: "light-1").phase, .queued)
        XCTAssertTrue(coordinator.pendingDeviceIDs.contains("light-1"))
        await waitUntil { coordinator.commandState(for: "light-1").phase == .sending }
        XCTAssertEqual(sendCount, 1)

        let confirmed = confirmedState(isOn: true)
        coordinator.recordObservation(
            deviceID: "light-1",
            confirmedState: confirmed,
            confirmsPendingCommand: true
        )

        XCTAssertEqual(coordinator.commandState(for: "light-1").phase, .applied)
        XCTAssertFalse(coordinator.pendingDeviceIDs.contains("light-1"))
        XCTAssertEqual(coordinator.confirmedStates["light-1"], confirmed)
        await waitUntil { coordinator.commandState(for: "light-1").phase == .idle }
        XCTAssertEqual(coordinator.commandState(for: "light-1").summary, "Confirmed")
        XCTAssertEqual(refreshCount, 0)
    }

    @MainActor
    func testTimeoutFailsCommandAndCleansExpectedState() async {
        let coordinator = makeCoordinator()
        var timeoutCount = 0
        coordinator.expectPower(deviceID: "light-1", isOn: true)
        coordinator.enqueue(
            deviceID: "light-1",
            coalescingKey: "power",
            summary: "Turning on",
            debounceNanoseconds: 0,
            send: {},
            refresh: {},
            timedOut: { timeoutCount += 1 }
        )

        await waitUntil { coordinator.commandState(for: "light-1").phase == .failed }

        XCTAssertEqual(timeoutCount, 1)
        XCTAssertEqual(coordinator.commandState(for: "light-1").lifecycle, .timedOut)
        XCTAssertEqual(coordinator.commandState(for: "light-1").summary, "No confirmation: Turning on")
        XCTAssertEqual(coordinator.commandState(for: "light-1").retryCount, 1)
        XCTAssertFalse(coordinator.pendingDeviceIDs.contains("light-1"))
        XCTAssertNil(coordinator.state.expectedStates["light-1"])
    }

    @MainActor
    func testLateConfirmationAfterTimeoutIsAccepted() async {
        let coordinator = makeCoordinator()
        coordinator.enqueue(
            deviceID: "light-1",
            coalescingKey: "brightness",
            summary: "Brightness 40 percent",
            debounceNanoseconds: 0,
            send: {},
            refresh: {},
            timedOut: {}
        )
        await waitUntil { coordinator.commandState(for: "light-1").phase == .failed }

        let lateState = confirmedState(isOn: true, brightness: 0.4)
        coordinator.recordObservation(
            deviceID: "light-1",
            confirmedState: lateState,
            confirmsPendingCommand: false
        )

        XCTAssertEqual(coordinator.commandState(for: "light-1").lifecycle, .confirmed)
        XCTAssertEqual(coordinator.commandState(for: "light-1").phase, .idle)
        XCTAssertEqual(coordinator.confirmedStates["light-1"], lateState)
    }

    @MainActor
    func testFailureFollowedByRetryExecutesRefreshAndCanConfirm() async {
        let coordinator = makeCoordinator()
        coordinator.enqueue(
            deviceID: "light-1",
            coalescingKey: "color",
            summary: "Changing color",
            debounceNanoseconds: 0,
            send: {},
            refresh: {},
            timedOut: {}
        )
        await waitUntil { coordinator.commandState(for: "light-1").phase == .sending }
        coordinator.fail(deviceIDs: ["light-1"], summary: "Vendor rejected the command")
        XCTAssertEqual(coordinator.commandState(for: "light-1").phase, .failed)
        XCTAssertEqual(coordinator.commandState(for: "light-1").lifecycle, .failed)

        var refreshCount = 0
        coordinator.retry(
            deviceID: "light-1",
            refresh: { refreshCount += 1 },
            timedOut: { XCTFail("The retry was confirmed") }
        )

        XCTAssertEqual(refreshCount, 1)
        XCTAssertEqual(coordinator.commandState(for: "light-1").phase, .sending)
        XCTAssertEqual(coordinator.commandState(for: "light-1").retryCount, 1)
        XCTAssertTrue(coordinator.state.recoveringDeviceIDs.contains("light-1"))
        let actualObserved = ReportedDeviceState(isOn: false, brightness: 0.35, red: 1, green: 1, blue: 1, kelvin: 3500)
        XCTAssertTrue(coordinator.reportedStateMatchesExpectation(deviceID: "light-1", reported: actualObserved))
        coordinator.recordObservation(
            deviceID: "light-1",
            confirmedState: confirmedState(isOn: true),
            confirmsPendingCommand: true
        )
        XCTAssertEqual(coordinator.commandState(for: "light-1").phase, .applied)
        XCTAssertFalse(coordinator.state.recoveringDeviceIDs.contains("light-1"))
    }

    @MainActor
    func testCancellationPreventsQueuedSendAndCleansExpectation() async {
        let coordinator = makeCoordinator()
        var sendCount = 0
        coordinator.expectBrightness(deviceID: "light-1", brightness: 0.8)
        coordinator.enqueue(
            deviceID: "light-1",
            coalescingKey: "brightness",
            summary: "Brightness 80 percent",
            debounceNanoseconds: 40_000_000,
            send: { sendCount += 1 },
            refresh: {},
            timedOut: {}
        )

        let cancelled = coordinator.cancel(deviceIDs: ["light-1"])
        XCTAssertEqual(cancelled, ["light-1"])
        XCTAssertEqual(coordinator.commandState(for: "light-1").phase, .idle)
        XCTAssertEqual(coordinator.commandState(for: "light-1").summary, "Cancelled")
        XCTAssertFalse(coordinator.pendingDeviceIDs.contains("light-1"))
        XCTAssertNil(coordinator.state.expectedStates["light-1"])

        try? await Task.sleep(nanoseconds: 60_000_000)
        XCTAssertEqual(sendCount, 0)
    }

    @MainActor
    func testCompletedCommandIsNotCancelledLater() async {
        let coordinator = makeCoordinator()
        coordinator.enqueue(
            deviceID: "light-1",
            coalescingKey: "power",
            summary: "Turning on",
            debounceNanoseconds: 0,
            send: {},
            refresh: {},
            timedOut: { XCTFail("The command was confirmed") }
        )

        await waitUntil { coordinator.commandState(for: "light-1").phase == .sending }
        coordinator.recordObservation(
            deviceID: "light-1",
            confirmedState: confirmedState(isOn: true),
            confirmsPendingCommand: true
        )
        await waitUntil { coordinator.commandState(for: "light-1").phase == .idle }

        XCTAssertTrue(coordinator.cancel().isEmpty)
        XCTAssertEqual(coordinator.commandState(for: "light-1").lifecycle, .confirmed)
    }

    @MainActor
    func testSupersededCommandWithSameKeySendsOnlyLatestOperation() async {
        let coordinator = makeCoordinator()
        var sentValues: [Int] = []
        for value in [20, 80] {
            coordinator.enqueue(
                deviceID: "light-1",
                coalescingKey: "brightness",
                summary: "Brightness \(value) percent",
                debounceNanoseconds: 25_000_000,
                send: { sentValues.append(value) },
                refresh: {},
                timedOut: {}
            )
        }

        await waitUntil { sentValues.count == 1 }
        XCTAssertEqual(sentValues, [80])
        XCTAssertEqual(coordinator.commandState(for: "light-1").summary, "Brightness 80 percent")
        coordinator.cancel(deviceIDs: ["light-1"])
    }

    @MainActor
    func testBroadCommandsTrackEveryDeviceIndependently() {
        let coordinator = makeCoordinator()
        for deviceID in ["light-1", "light-2", "light-3"] {
            coordinator.enqueue(
                deviceID: deviceID,
                coalescingKey: "power",
                summary: "Turning off",
                debounceNanoseconds: 100_000_000,
                send: {},
                refresh: {},
                timedOut: {}
            )
        }

        XCTAssertEqual(coordinator.pendingDeviceIDs, ["light-1", "light-2", "light-3"])
        XCTAssertTrue(coordinator.commandStates.values.allSatisfy { $0.phase == .queued })
        XCTAssertEqual(coordinator.cancel(), ["light-1", "light-2", "light-3"])
        XCTAssertTrue(coordinator.pendingDeviceIDs.isEmpty)
    }

    @MainActor
    func testExpectedStateMatchingUsesExistingProtocolTolerances() {
        let coordinator = makeCoordinator()
        coordinator.expectPower(deviceID: "light-1", isOn: true)
        coordinator.expectBrightness(deviceID: "light-1", brightness: 0.5)
        coordinator.expectColor(deviceID: "light-1", red: 0.8, green: 0.2, blue: 0.1)

        XCTAssertTrue(coordinator.reportedStateMatchesExpectation(
            deviceID: "light-1",
            reported: .init(isOn: true, brightness: 0.52, red: 0.75, green: 0.24, blue: 0.12, kelvin: 3_500)
        ))
        XCTAssertFalse(coordinator.reportedStateMatchesExpectation(
            deviceID: "light-1",
            reported: .init(isOn: true, brightness: 0.6, red: 0.8, green: 0.2, blue: 0.1, kelvin: 3_500)
        ))

        coordinator.expectKelvin(deviceID: "light-1", kelvin: 3_000)
        XCTAssertNil(coordinator.state.expectedStates["light-1"]?.color)
        XCTAssertTrue(coordinator.reportedStateMatchesExpectation(
            deviceID: "light-1",
            reported: .init(isOn: true, brightness: 0.5, red: 1, green: 1, blue: 1, kelvin: 3_100)
        ))
    }

    @MainActor
    func testLIFXColourExpectationMatchesWhatTheBulbActuallyReports() {
        // A LIFX bulb keeps brightness in its own HSBK channel, so
        // `LightManager.sendColor` sends only hue and saturation and
        // `lifxDidUpdate` rebuilds the reported colour at full brightness.
        // Recording the raw picked colour instead missed by (1 - value), which
        // is far outside the 0.06 tolerance for anything but a near-maximal
        // colour: the command never confirmed, timed out after 3.5 s, and told
        // the user the light "did not confirm the change" while the bulb had in
        // fact applied it. Most catalog theme colours are in that range.
        let picked = Color(red: 0.31, green: 0.12, blue: 0.66) // a dim violet
        let hsb = picked.hsbComponents
        XCTAssertLessThan(hsb.b, 0.94, "the fixture for this test must be below full value")

        // What the bulb sends back once it has applied that hue and saturation.
        let reportedColor = Color(hue: hsb.h, saturation: hsb.s, brightness: 1)
        let reported = reportedColor.rgbComponents
        let observation = ReportedDeviceState(
            isOn: true,
            brightness: 0.4,
            red: reported.r,
            green: reported.g,
            blue: reported.b,
            kelvin: 3_500
        )

        let coordinator = makeCoordinator()
        let normalized = picked.lifxReportedEquivalent.rgbComponents
        coordinator.expectColor(deviceID: "lifx-1", red: normalized.r, green: normalized.g, blue: normalized.b)
        XCTAssertTrue(
            coordinator.reportedStateMatchesExpectation(deviceID: "lifx-1", reported: observation),
            "a LIFX colour command must confirm against the state the bulb reports"
        )

        // The unnormalized expectation is what used to be recorded, and it is
        // exactly what this test exists to keep out.
        let raw = picked.rgbComponents
        coordinator.expectColor(deviceID: "lifx-2", red: raw.r, green: raw.g, blue: raw.b)
        XCTAssertFalse(
            coordinator.reportedStateMatchesExpectation(deviceID: "lifx-2", reported: observation),
            "the raw picked colour cannot match, which is why it must not be the expectation"
        )

        // Govee reports the RGB it was given, so its expectation is unchanged.
        XCTAssertEqual(Color.white.lifxReportedEquivalent.rgbComponents.r, 1, accuracy: 0.001)
    }

    @MainActor
    func testSimulatedCommandsNeverSendToTransport() async {
        let coordinator = makeCoordinator()
        var sendCount = 0
        var failureCount = 0
        coordinator.enqueue(
            deviceID: "demo:1",
            coalescingKey: "power",
            summary: "Turning on",
            simulated: .init(isStale: { false }, didFail: { failureCount += 1 }),
            send: { sendCount += 1 },
            refresh: {},
            timedOut: {}
        )
        await waitUntil { coordinator.commandState(for: "demo:1").phase == .applied }

        XCTAssertEqual(sendCount, 0)
        XCTAssertEqual(failureCount, 0)
        XCTAssertFalse(coordinator.pendingDeviceIDs.contains("demo:1"))
        await waitUntil { coordinator.commandState(for: "demo:1").phase == .idle }
        XCTAssertEqual(coordinator.commandState(for: "demo:1").lifecycle, .confirmed)

        coordinator.enqueue(
            deviceID: "demo:2",
            coalescingKey: "power",
            summary: "Turning off",
            simulated: .init(isStale: { true }, didFail: { failureCount += 1 }),
            send: { sendCount += 1 },
            refresh: {},
            timedOut: {}
        )
        await waitUntil { coordinator.commandState(for: "demo:2").phase == .failed }
        XCTAssertEqual(sendCount, 0)
        XCTAssertEqual(failureCount, 1)
    }

    @MainActor
    func testUnconfirmedSegmentSendAndRecoveryActionsAreCoordinated() async {
        let coordinator = makeCoordinator()
        coordinator.recordUnconfirmedSend(deviceID: "light-1", summary: "Applying layout")
        XCTAssertEqual(coordinator.commandState(for: "light-1").phase, .sending)
        await waitUntil { coordinator.commandState(for: "light-1").phase == .applied }
        await waitUntil { coordinator.commandState(for: "light-1").phase == .idle }
        XCTAssertEqual(coordinator.commandState(for: "light-1").summary, "Sent")

        var refreshCount = 0
        coordinator.recover(deviceID: "light-2") { refreshCount += 1 }
        XCTAssertEqual(refreshCount, 1)
        XCTAssertTrue(coordinator.pendingDeviceIDs.contains("light-2"))
        XCTAssertEqual(coordinator.commandState(for: "light-2").phase, .sending)
    }

    /// A connection check asks only whether the light is there. This used to
    /// end as Applied whatever the light said, so a lost change looked made.
    @MainActor
    func testAConnectionCheckEndsOnAStateReadingButNeverPassesOffALostChange() {
        let coordinator = makeCoordinator()
        coordinator.expectPower(deviceID: "light-1", isOn: true)
        coordinator.recover(deviceID: "light-1") {}

        // Discovery proves reachability but does not contain a fresh state.
        coordinator.recordObservation(deviceID: "light-1", confirmedState: confirmedState(isOn: true),
                                      confirmsPendingCommand: false)
        XCTAssertTrue(coordinator.pendingDeviceIDs.contains("light-1"))

        func observe(isOn: Bool) {
            let reading = ReportedDeviceState(isOn: isOn, brightness: 0.4, red: 1, green: 1, blue: 1, kelvin: 3500)
            coordinator.recordObservation(
                deviceID: "light-1", confirmedState: confirmedState(isOn: isOn, brightness: 0.4),
                confirmsPendingCommand: coordinator.reportedStateMatchesExpectation(deviceID: "light-1", reported: reading))
        }
        observe(isOn: false)
        XCTAssertFalse(coordinator.pendingDeviceIDs.contains("light-1"), "Any state reading answers the check")
        XCTAssertTrue(coordinator.state.recoveringDeviceIDs.isEmpty)
        XCTAssertNil(coordinator.state.expectedStates["light-1"])
        XCTAssertEqual(coordinator.confirmedStates["light-1"]?.isOn, false, "What it reported is kept as reported")
        XCTAssertEqual(coordinator.commandState(for: "light-1").phase, .failed,
                       "It is off, and it was asked to be on")

        observe(isOn: true)
        XCTAssertEqual(coordinator.commandState(for: "light-1").lifecycle, .confirmed,
                       "The failure goes once the light shows what was asked")
        XCTAssertTrue(coordinator.state.failedExpectations.isEmpty)
    }

    @MainActor
    func testUnansweredRecoveryTimesOutAndAllowsLateStateReadings() async {
        let coordinator = makeCoordinator()
        var timeoutCount = 0
        coordinator.recover(deviceID: "light-1", timedOut: { timeoutCount += 1 }) {}
        await waitUntil { coordinator.commandState(for: "light-1").lifecycle == .timedOut }
        XCTAssertEqual(timeoutCount, 1)
        XCTAssertFalse(coordinator.pendingDeviceIDs.contains("light-1"))
        XCTAssertTrue(coordinator.state.recoveringDeviceIDs.isEmpty)

        coordinator.recordObservation(deviceID: "light-1", confirmedState: confirmedState(isOn: false),
                                      confirmsPendingCommand: false)
        XCTAssertEqual(coordinator.commandState(for: "light-1").lifecycle, .confirmed)
        XCTAssertEqual(coordinator.confirmedStates["light-1"]?.isOn, false)
    }

    @MainActor
    func testNewCommandReplacesRecoveryWithItsOwnExpectation() {
        let coordinator = makeCoordinator()
        coordinator.recover(deviceID: "light-1") {}
        coordinator.expectPower(deviceID: "light-1", isOn: true)
        coordinator.markQueued("light-1", summary: "Turning on")
        XCTAssertFalse(coordinator.state.recoveringDeviceIDs.contains("light-1"))
        XCTAssertFalse(coordinator.reportedStateMatchesExpectation(
            deviceID: "light-1",
            reported: .init(isOn: false, brightness: 1, red: 1, green: 1, blue: 1, kelvin: 3500)
        ))
        coordinator.cancel(deviceIDs: ["light-1"])
    }

    @MainActor
    func testStateSnapshotRestoresPendingAndExpectedStateAfterWorkspaceTransition() {
        let coordinator = makeCoordinator()
        coordinator.expectPower(deviceID: "light-1", isOn: true)
        coordinator.markQueued("light-1", summary: "Turning on")
        coordinator.recordObservation(
            deviceID: "light-2",
            confirmedState: confirmedState(isOn: false),
            confirmsPendingCommand: false
        )
        let liveState = coordinator.state

        coordinator.cancelAllTasks(clearPendingAndExpectations: true)
        XCTAssertTrue(coordinator.pendingDeviceIDs.isEmpty)
        XCTAssertTrue(coordinator.state.expectedStates.isEmpty)

        coordinator.restore(liveState)
        XCTAssertEqual(coordinator.state, liveState)
    }

    @MainActor
    private func makeCoordinator() -> CommandCoordinator {
        CommandCoordinator(timing: .init(
            defaultDebounceNanoseconds: 2_000_000,
            confirmationRefreshNanoseconds: 15_000_000,
            commandTimeoutNanoseconds: 45_000_000,
            appliedDisplayNanoseconds: 8_000_000,
            simulatedResultNanoseconds: 2_000_000,
            unconfirmedAppliedNanoseconds: 2_000_000
        ))
    }

    private func confirmedState(
        isOn: Bool,
        brightness: Double = 1
    ) -> ConfirmedDeviceState {
        ConfirmedDeviceState(
            isOn: isOn,
            brightness: brightness,
            colorHex: "#FFFFFF",
            kelvin: 3_500,
            confirmedAt: Date(timeIntervalSince1970: 1_700_000_000)
        )
    }

    @MainActor
    private func waitUntil(
        _ condition: @escaping @MainActor () -> Bool,
        attempts: Int = 500
    ) async {
        for _ in 0..<attempts {
            if condition() { return }
            try? await Task.sleep(nanoseconds: 1_000_000)
        }
        XCTFail("Timed out waiting for command lifecycle transition")
    }
}
