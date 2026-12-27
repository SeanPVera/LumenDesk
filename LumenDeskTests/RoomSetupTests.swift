import XCTest
@testable import LumenDesk

/// Finding lights and setting up a room: what the search may claim, and that
/// nothing is saved until it is finished. (LD-02 to LD-06)
@MainActor
final class RoomSetupTests: XCTestCase {
    // MARK: LD-02

    private func outcome(_ change: (inout DiscoveryOutcome.Evidence) -> Void) -> DiscoveryOutcome {
        var evidence = DiscoveryOutcome.Evidence()
        evidence.hasScanned = true
        evidence.interfaces = ["en0 192.0.2.5/24"]
        evidence.probes = [DiscoveryProbeReport(datagramsSent: 253, addressesUnoccupied: 240)]
        change(&evidence)
        return .resolve(evidence)
    }

    /// Rows that move while a search runs send a tap to the wrong light.
    func testLightsKeepTheirRowsWhileTheSearchRuns() {
        struct Row: Identifiable { let id: String }
        func arranged(_ order: FirstSeenOrder, _ ids: [String]) -> [String] { order.arrange(ids.map(Row.init)).map(\.id) }
        var order = FirstSeenOrder()
        order.add(["shelf", "strip"])
        // Named, the lights sort differently, and two more have answered.
        XCTAssertEqual(arranged(order, ["bedside", "desk", "shelf", "strip"]), ["shelf", "strip", "bedside", "desk"])
        order.add(["bedside", "desk", "shelf", "strip"])
        XCTAssertEqual(arranged(order, ["strip", "desk", "shelf", "bedside"]), ["shelf", "strip", "bedside", "desk"])
        // One that goes leaves the others where they were, and gets its place back.
        XCTAssertEqual(arranged(order, ["strip", "desk", "bedside"]), ["strip", "bedside", "desk"])
        XCTAssertEqual(arranged(FirstSeenOrder(), ["a", "b"]), ["a", "b"])
    }

    func testSilenceIsNeverCalledADeniedPermission() {
        XCTAssertEqual(outcome { _ in }, .nothingAnswered(interfaces: "en0 192.0.2.5/24"),
                       "Empty addresses are what a sweep finds, not a refusal")
        XCTAssertEqual(outcome { $0.permissionDenied = true }, .permissionDenied)
        XCTAssertTrue(outcome { $0.permissionDenied = true }.suggestsSettings)
        XCTAssertFalse(outcome { _ in }.detail.contains("denied"))
    }

    func testEachCauseHasItsOwnAnswer() {
        XCTAssertEqual(outcome { $0.interfaces = [] }, .noNetwork)
        XCTAssertFalse(outcome { $0.interfaces = [] }.suggestsSettings, "Settings doesn't join Wi-Fi for you")
        XCTAssertEqual(outcome { $0.goveeReady = false }, .goveePortInUse)
        XCTAssertEqual(outcome { $0.goveeReady = false; $0.lifxReady = false }, .socketsUnavailable)
        XCTAssertEqual(outcome { $0.hasUnpairedController = true }, .controllerNeedsPairing)
        XCTAssertEqual(outcome { $0.probes = [DiscoveryProbeReport(datagramsFailed: 4, lastError: "No route to host")] },
                       .blocked(reason: "No route to host", everything: true))
        XCTAssertEqual(outcome { $0.respondingLights = 1; $0.knownLights = 2; $0.permissionDenied = true },
                       .found(responding: 1, known: 2), "A light that answers settles it")
        XCTAssertEqual(outcome { $0.isScanning = true; $0.scanPhase = "Probing" }, .searching(phase: "Probing"))
        XCTAssertEqual(outcome { $0.hasScanned = false }, .notStarted)
    }

    func testOnlyMdnsPolicyDenialCountsAsProof() {
        XCTAssertTrue(NanoleafClient.isPolicyDenial(-65_570))
        XCTAssertFalse(NanoleafClient.isPolicyDenial(-65_563))
        XCTAssertFalse(NanoleafClient.isPolicyDenial(nil))
    }

    func testNothingSearchesBeforeSomeoneAsksAndTheSampleRoomIsNotAsking() async throws {
        let rig = LightRig(connected: false)
        XCTAssertFalse(rig.manager.canSearchUnasked)
        rig.manager.resumeWorkspace()
        XCTAssertEqual(rig.transportsOpened, 0, "No socket, so no permission prompt")
        XCTAssertEqual(rig.manager.discoveryOutcome, .notStarted)

        rig.manager.enterDemoMode()
        rig.manager.findLights()
        rig.manager.exitDemoMode()
        rig.manager.resumeWorkspace()
        XCTAssertEqual(rig.transportsOpened, 0)

        // Next launch it still waits; someone with rooms already does not.
        XCTAssertFalse(rig.relaunched(connected: false).manager.canSearchUnasked)
        rig.manager.addRoom(named: "Bedroom")
        XCTAssertTrue(rig.manager.canSearchUnasked)
    }

    func testFindLightsStartsTheSearchAndIsRememberedNextLaunch() async throws {
        let rig = LightRig(connected: false)
        rig.manager.findLights()
        XCTAssertEqual(rig.transportsOpened, 2)
        XCTAssertTrue(rig.manager.isScanning)
        XCTAssertEqual(rig.lifx.discoveries, 1)
        let next = rig.relaunched(connected: false)
        XCTAssertTrue(next.manager.canSearchUnasked)
        next.manager.resumeWorkspace()
        XCTAssertEqual(next.lifx.discoveries, 1)
    }

    func testComingBackSearchesAgainOnlyWhenThatCouldHelp() {
        for outcome in [DiscoveryOutcome.permissionDenied, .noNetwork, .nothingAnswered(interfaces: "en0")] {
            XCTAssertTrue(outcome.isWorthRetryingOnReturn, "\(outcome)")
        }
        for outcome in [DiscoveryOutcome.notStarted, .found(responding: 1, known: 1), .searching(phase: "")] {
            XCTAssertFalse(outcome.isWorthRetryingOnReturn, "\(outcome)")
        }
    }

    func testARefusalFromTheSystemIsShownAndClearedByTheNextSearch() async throws {
        let rig = LightRig(connected: false)
        rig.manager.findLights()
        rig.manager.retryDiscoveryAfterReturning()
        XCTAssertEqual(rig.lifx.discoveries, 1, "Already looking")

        // The prompt was answered No while the first search ran.
        rig.manager.nanoleaf.onDiscoveryDenied?()
        rig.manager.isScanning = false
        XCTAssertEqual(rig.manager.discoveryOutcome, .permissionDenied)

        // Back from Settings: one more search, starting with a clean slate.
        rig.manager.retryDiscoveryAfterReturning()
        XCTAssertEqual(rig.lifx.discoveries, 2)
        XCTAssertFalse(rig.manager.localNetworkDenied)

        // Once something answers, coming back to the app is not a reason to.
        try await rig.addLIFX("Lamp")
        rig.manager.isScanning = false
        rig.manager.retryDiscoveryAfterReturning()
        XCTAssertEqual(rig.lifx.discoveries, 2)
    }

    // MARK: LD-03

    func testPairingNamesEveryModelItCanDrive() {
        for word in ["Shapes", "Aurora", "Essentials"] {
            XCTAssertTrue(NanoleafPairingView.supportedModels.contains(word), word)
        }
        for model in ["NL42", "NL22", "NL75K1"] { XCTAssertNotNil(NanoleafProductFamily(model: model), model) }
    }

    // MARK: LD-04

    func testLeavingSetupChangesNothing() async throws {
        let rig = LightRig()
        let bedside = try await rig.addLIFX("Bedside"), lamp = try await rig.addLIFX("Lamp")
        let bedroom = try rig.room("Bedroom", [bedside])
        let before = rig.manager.rooms, names = rig.manager.customNames

        var draft = RoomSetupDraft()
        draft.destinationID = bedroom.id
        XCTAssertFalse(draft.hasChanges(existing: rig.manager.rooms))
        draft.setIncluded(true, lightID: bedside.id)
        draft.setIncluded(true, lightID: lamp.id)
        draft.addRoom(named: "Kitchen")
        draft.place(lamp.id, at: PlanAnchor(x: 0.1, y: 0.1))
        draft.rename(lamp.id, to: "Counter", current: lamp.label)
        XCTAssertTrue(draft.hasChanges(existing: rig.manager.rooms))
        XCTAssertEqual(draft.stagedRoom(existing: rig.manager.rooms)?.lightIDs, [bedside.id, lamp.id])

        // Cancel, Close, a swipe, or Back and then Cancel: the draft is gone.
        XCTAssertEqual(rig.manager.rooms, before)
        XCTAssertEqual(rig.manager.customNames, names)
        let next = rig.relaunched().manager
        XCTAssertEqual(next.rooms.map(\.name), ["Bedroom"])
        XCTAssertEqual(next.rooms.first?.lightIDs, [bedside.id])
        XCTAssertTrue(next.customNames.isEmpty)
    }

    func testAFailedFinishKeepsEverythingAndTheSameDraftFinishesLater() async throws {
        let rig = LightRig()
        let lamp = try await rig.addLIFX("Lamp")
        var draft = RoomSetupDraft()
        draft.addRoom(named: "Kitchen")
        draft.setIncluded(true, lightID: lamp.id)
        draft.rename(lamp.id, to: "Counter", current: lamp.label)

        rig.store.isFull = true
        XCTAssertThrowsError(try rig.manager.commitRoomSetup(draft))
        XCTAssertTrue(rig.manager.rooms.isEmpty)
        XCTAssertEqual(lamp.label, "Lamp")

        rig.store.isFull = false
        XCTAssertEqual(try rig.manager.commitRoomSetup(draft), draft.destinationID)
        let next = rig.relaunched().manager
        XCTAssertEqual(next.rooms.map(\.name), ["Kitchen"])
        XCTAssertEqual(next.customNames[lamp.id], "Counter")
    }

    // MARK: LD-05

    func testPairingFromTheBedroomIntoTheKitchenStaysInTheKitchen() async throws {
        let rig = LightRig()
        let bedside = try await rig.addLIFX("Bedside")
        let bedroom = try rig.room("Bedroom", [bedside])
        let kitchenID = try XCTUnwrap(rig.manager.addRoom(named: "Kitchen"))
        let wall = LightDevice(id: "nanoleaf:S1", brand: .nanoleaf, backendID: "S1", name: "Wall", address: "192.0.2.80", sku: "NL42")
        rig.manager.upsert(wall)

        // Opened from Bedroom, so that is the default; pairing writes through
        // the same destination the placement step reads.
        var draft = RoomSetupDraft()
        draft.destinationID = bedroom.id
        draft.destinationID = kitchenID
        draft.setIncluded(true, lightID: wall.id)
        XCTAssertNil(rig.manager.room(forLightID: wall.id), "Nothing moves while setup is open")
        XCTAssertEqual(draft.stagedRoom(existing: rig.manager.rooms)?.name, "Kitchen")

        XCTAssertEqual(try rig.manager.commitRoomSetup(draft), kitchenID)
        XCTAssertEqual(rig.manager.room(forLightID: wall.id)?.id, kitchenID)
        let next = rig.relaunched().manager
        XCTAssertEqual(next.rooms.first { $0.id == kitchenID }?.lightIDs, [wall.id])
        XCTAssertEqual(next.rooms.first { $0.id == bedroom.id }?.lightIDs, [bedside.id])
    }

    func testAMovedLightLeavesItsOldRoomAndNobodyElseShifts() async throws {
        let rig = LightRig()
        let a = try await rig.addLIFX("Alpha"), b = try await rig.addLIFX("Bravo"), c = try await rig.addLIFX("Charlie")
        let bedroom = try rig.room("Bedroom", [a, b])
        var draft = RoomSetupDraft()
        draft.addRoom(named: "Kitchen")
        draft.setIncluded(true, lightID: b.id)
        draft.setIncluded(true, lightID: c.id)
        draft.place(c.id, at: PlanAnchor(x: 0.9, y: 0.9))
        _ = try rig.manager.commitRoomSetup(draft)
        XCTAssertEqual(rig.manager.rooms.first { $0.id == bedroom.id }?.lightIDs, [a.id])
        let kitchen = try XCTUnwrap(rig.manager.rooms.first { $0.name == "Kitchen" })
        XCTAssertEqual(kitchen.lightIDs, [b.id, c.id])
        XCTAssertEqual(kitchen.anchor(for: c.id), PlanAnchor(x: 0.9, y: 0.9))
        XCTAssertEqual(rig.manager.rooms.flatMap(\.lightIDs).count, 3, "Each light is in one room")
    }

    // MARK: LD-06

    func testEveryPendingNameIsSavedAndTheSilentLightIsCounted() async throws {
        let rig = LightRig()
        let a = try await rig.addLIFX("Lamp"), b = try await rig.addLIFX("Shelf"), c = try await rig.addLIFX("Bedside")
        c.isStale = true
        var draft = RoomSetupDraft()
        draft.addRoom(named: "Bedroom")
        for light in [a, b, c] { draft.setIncluded(true, lightID: light.id) }
        // Typed, and Return never pressed.
        draft.rename(a.id, to: "Reading ", current: a.label)
        draft.rename(b.id, to: "Books", current: b.label)
        let staged = try XCTUnwrap(draft.stagedRoom(existing: []))
        XCTAssertEqual(RoomCommissioningProgress.unresolvedIDs(in: staged.lightIDs, manager: rig.manager), [c.id])
        XCTAssertEqual(RoomCommissioningProgress.unresolvedIDs(in: ["lifx:gone"], manager: rig.manager), ["lifx:gone"])

        _ = try rig.manager.commitRoomSetup(draft)
        XCTAssertEqual([a.label, b.label, c.label], ["Reading", "Books", "Bedside"])
        let next = rig.relaunched().manager
        XCTAssertEqual(next.customNames[a.id], "Reading")
        XCTAssertEqual(next.customNames[b.id], "Books")
        XCTAssertNil(next.customNames[c.id])
        XCTAssertEqual(next.rooms.first?.lightIDs.count, 3, "Opening anyway keeps the light that didn't answer")
    }

    func testNamesAreCheckedAgainstTheOthersAsTheyWillBe() {
        var draft = RoomSetupDraft()
        let others = [(id: "a", name: "Lamp"), (id: "b", name: "Shelf")]
        draft.rename("a", to: "shelf", current: "Lamp")
        XCTAssertNotNil(draft.nameNote(for: "a", others: others))
        draft.rename("b", to: "Books", current: "Shelf")
        XCTAssertNil(draft.nameNote(for: "a", others: others), "The other light is being renamed too")
        draft.rename("a", to: "  ", current: "Lamp")
        XCTAssertNotNil(draft.nameNote(for: "a", others: others))
        draft.rename("a", to: "Lamp", current: "Lamp")
        XCTAssertNil(draft.names["a"])
    }
}
