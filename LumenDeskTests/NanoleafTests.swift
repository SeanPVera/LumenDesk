import SwiftUI
import XCTest
@testable import LumenDesk

final class NanoleafTests: XCTestCase {
    func testAddressesAndAdvertisedPorts() throws {
        let endpoint = try NanoleafEndpoint(host: " shapes.local. ", port: 17000)
        XCTAssertEqual(try endpoint.url(path: "/api/v1/new").absoluteString, "http://shapes.local.:17000/api/v1/new")
        XCTAssertEqual(try NanoleafEndpoint(host: "192.168.1.42").port, 16021)
        XCTAssertNotNil(try NanoleafEndpoint(host: "fd00::42").url(path: "/api/v1/new"))
        for host in ["", "http://192.168.1.42", "host/path", "user@host", "host?token=1", "host:1234", "two hosts"] {
            XCTAssertThrowsError(try NanoleafEndpoint(host: host), host)
        }
        XCTAssertThrowsError(try NanoleafEndpoint(host: "host", port: 0))
        XCTAssertThrowsError(try NanoleafEndpoint(host: "host", port: 65536))
    }

    func testCommandUnitsAndBounds() throws {
        let color = NanoleafProtocol.color(hue: 0.5, saturation: 0.75, brightness: 0.23)
        XCTAssertEqual(color["hue"] as? [String: Int], ["value": 180])
        XCTAssertEqual(color["sat"] as? [String: Int], ["value": 75])
        XCTAssertEqual(color["brightness"] as? [String: Int], ["value": 23])
        XCTAssertEqual(NanoleafProtocol.color(hue: 1, saturation: 1)["hue"] as? [String: Int], ["value": 0])
        XCTAssertNil(NanoleafProtocol.color(hue: 0, saturation: 1)["brightness"])
        XCTAssertEqual(NanoleafProtocol.percent(.nan), 0)
        XCTAssertEqual(NanoleafProtocol.percent(-1), 0)
        XCTAssertEqual(NanoleafProtocol.percent(5), 100)
        XCTAssertEqual(NanoleafProtocol.kelvin(9000), 6500)
        XCTAssertEqual(NanoleafProtocol.kelvin(500), 1200)
    }

    func testShapesIdentificationAndReservedEffects() throws {
        let fixture = NanoleafFixture()
        XCTAssertTrue(try fixture.info().isShapes)
        XCTAssertEqual(try fixture.info().appearance, .init(colorMode: "hs"))
        fixture.setAppearance("effect", effect: "Northern Lights")
        XCTAssertEqual(try fixture.info().appearance.effect, "Northern Lights")
        fixture.setAppearance("effect", effect: "*Dynamic*")
        XCTAssertNil(try fixture.info().appearance.effect)
        fixture.model = "NL29"
        XCTAssertFalse(try fixture.info().isShapes)
        XCTAssertNil(try fixture.info().family)
        fixture.model = "NL22"
        XCTAssertFalse(try fixture.info().isShapes)
        XCTAssertEqual(try fixture.info().family, .lightPanels)
    }

    func testProductFamiliesPickTheirStreamProtocolAndTouch() {
        XCTAssertEqual(NanoleafProductFamily(model: "NL42"), .shapes)
        XCTAssertEqual(NanoleafProductFamily(model: " nl22 "), .lightPanels)
        XCTAssertEqual(NanoleafProductFamily(model: "NL75K1E100"), .essentials)
        XCTAssertEqual(NanoleafProductFamily(model: " nl75k1 "), .essentials)
        XCTAssertEqual(NanoleafProductFamily(model: "NL75"), .essentials)
        XCTAssertNil(NanoleafProductFamily(model: "NL29"))
        XCTAssertNil(NanoleafProductFamily(model: nil))
        XCTAssertEqual(NanoleafProductFamily.shapes.streamProtocol, .v2)
        XCTAssertEqual(NanoleafProductFamily.lightPanels.streamProtocol, .v1)
        XCTAssertNil(NanoleafProductFamily.essentials.streamProtocol)
        XCTAssertTrue(NanoleafProductFamily.shapes.sensesTouch)
        XCTAssertFalse(NanoleafProductFamily.lightPanels.sensesTouch)
        XCTAssertFalse(NanoleafProductFamily.essentials.sensesTouch)
        XCTAssertEqual(NanoleafProductFamily.lightPanels.displayName, "Aurora")
        XCTAssertEqual(NanoleafProductFamily.essentials.displayName, "Essentials")
        let wall = LightDevice(id: "nanoleaf:S1", brand: .nanoleaf, backendID: "S1", name: "Hall",
                               address: "192.0.2.5", sku: "NL22")
        XCTAssertEqual(wall.nanoleafFamily, .lightPanels)
        XCTAssertEqual(wall.nanoleafProductName, "Aurora")
        let essentials = LightDevice(id: "nanoleaf:B1", brand: .nanoleaf, backendID: "B1", name: "Lamp",
                                     address: "192.0.2.7", sku: "NL75K1E100")
        XCTAssertEqual(essentials.nanoleafFamily, .essentials)
        XCTAssertEqual(essentials.nanoleafProductName, "Essentials")
        let bulb = LightDevice(id: "govee:x", brand: .govee, backendID: "x", name: "Strip", address: "192.0.2.6", sku: "NL22")
        XCTAssertNil(bulb.nanoleafFamily, "only a Nanoleaf device has a Nanoleaf family")
    }

    @MainActor
    func testPairingFetchesIdentityBeforeSavingCredential() async throws {
        let fixture = NanoleafFixture()
        let store = MemoryNanoleafCredentials()
        let client = makeClient(fixture, store: store)
        var updates: [String] = []
        client.onUpdate = { pairing, _ in updates.append(pairing.serial) }
        try await client.pair(endpoint: fixture.endpoint, serviceID: "bonjour-id")
        XCTAssertEqual(store.pairings.first?.serial, "SHAPES123")
        XCTAssertEqual(store.pairings.first?.serviceID, "bonjour-id")
        XCTAssertEqual(store.pairings.first?.token, "testToken123")
        XCTAssertEqual(updates, ["SHAPES123"])
        XCTAssertEqual(fixture.requests.map(\.httpMethod), ["POST", "GET"])
        XCTAssertEqual(fixture.requests.first?.url?.port, 16021)
        XCTAssertEqual(fixture.requests.last?.url?.path, "/api/v1/testToken123")
    }

    @MainActor
    func testDiscoveryCannotRetargetStoredCredentialButExplicitPairingCan() async throws {
        let fixture = NanoleafFixture()
        let store = MemoryNanoleafCredentials()
        let client = makeClient(fixture, store: store)
        defer { client.pause() }
        try await client.pair(endpoint: fixture.endpoint, serviceID: "bonjour-id")
        let trusted = try XCTUnwrap(store.pairings.first)
        let replacement = try NanoleafEndpoint(host: "other.local", port: 17000)
        var candidates: [NanoleafCandidate] = []
        client.onCandidates = { candidates = $0 }
        client.didResolveCandidate(.init(id: "bonjour-id", name: "New advertisement", endpoint: replacement, model: "NL42"))
        XCTAssertFalse(client.hasWork(trusted.serial))
        XCTAssertEqual(fixture.requests.count, 2, "discovery must not send a stored token to another host")
        XCTAssertEqual(store.pairings.first, trusted)
        XCTAssertEqual(candidates.first?.endpoint, replacement)

        client.didResolveCandidate(.init(id: "changed-id", name: "Known endpoint", endpoint: fixture.endpoint, model: "NL42"))
        try await waitUntil { !client.hasWork(trusted.serial) }
        XCTAssertEqual(store.pairings.first, trusted, "discovery cannot change the saved service identity either")
        XCTAssertEqual(fixture.requests.last?.url?.host, fixture.endpoint.host)

        try await client.pair(endpoint: replacement, serviceID: "bonjour-id")
        XCTAssertEqual(store.pairings.first?.endpoint, replacement)
        XCTAssertEqual(fixture.requests.suffix(2).map { $0.url?.host }, [replacement.host, replacement.host])
    }

    func testControllerInfoRejectsInvalidNumericStateBeforePublishing() throws {
        let fixture = NanoleafFixture()
        let valid = try fixture.info()
        XCTAssertEqual(valid.state.brightness.value, 80)
        for brightness in [String(Int.max), String(Int.min), "-1", "101", "true", "\"100\""] {
            let info = Data(#"{"name":"Shapes","serialNo":"S","model":"NL42","state":{"on":{"value":true},"brightness":{"value":\#(brightness)},"hue":{"value":0},"sat":{"value":100},"ct":{"value":3500},"colorMode":"hs"},"effects":{"select":"*Solid*","effectsList":[]}}"#.utf8)
            XCTAssertThrowsError(try JSONDecoder().decode(NanoleafInfo.self, from: info), brightness)
        }
        let boundary = Data(#"{"name":"Shapes","serialNo":"S","model":"NL22","state":{"on":{"value":true},"brightness":{"value":100},"hue":{"value":360},"sat":{"value":100},"ct":{"value":6500},"colorMode":"hs"},"effects":{"select":"*Solid*","effectsList":[]}}"#.utf8)
        XCTAssertEqual(try JSONDecoder().decode(NanoleafInfo.self, from: boundary).state.brightness.value, 100)
        XCTAssertEqual(LumenFader.percent(Double(Int.max)), "100%")
        XCTAssertEqual(LumenFader.percent(-Double.greatestFiniteMagnitude), "0%")
        XCTAssertEqual(LumenFader.percent(.nan), "0%")
        XCTAssertEqual(LumenFader.percent(.infinity), "0%")
    }

    @MainActor
    func testAuroraLightPanelsPair() async throws {
        let fixture = NanoleafFixture()
        fixture.model = "NL22"
        let store = MemoryNanoleafCredentials()
        let client = makeClient(fixture, store: store)
        try await client.pair(endpoint: fixture.endpoint)
        XCTAssertEqual(store.pairings.first?.serial, "SHAPES123")
        XCTAssertEqual(client.family("SHAPES123"), .lightPanels)
    }

    func testEssentialsBulbDecodeToleratesOmissionsWithoutInventingState() throws {
        // A single-emitter bulb in a colour mode: no `effects` block, and a
        // `ct` of 0. The strict panel decode rejects this exact shape, which is
        // the "unreadable response" a bulb hit before it got its own path.
        let bulb = Data(#"{"name":"Lamp","serialNo":"BULB123","model":"NL75K1E100","state":{"on":{"value":true},"brightness":{"value":55},"hue":{"value":210},"sat":{"value":90},"ct":{"value":0},"colorMode":"hs"}}"#.utf8)
        let info = try NanoleafInfo.read(bulb)
        XCTAssertEqual(info.family, .essentials)
        XCTAssertEqual(info.serialNo, "BULB123")
        XCTAssertTrue(info.state.on.value, "the reported power state must survive, not be invented")
        XCTAssertEqual(info.effects.effectsList, [], "a bulb reporting no effect list must decode, not throw")
        XCTAssertEqual(info.state.brightness.value, 55)
        XCTAssertEqual(info.state.hue.value, 210)
        XCTAssertEqual(info.state.ct.value, 2700, "a colour-mode bulb's ct of 0 falls back to a safe neutral white")
        XCTAssertEqual(info.appearance, .init(colorMode: "hs"))

        // Plain NL75K1 (no packaging suffix) is still an Essentials bulb.
        let plain = Data(#"{"name":"Lamp","serialNo":"B3","model":"NL75K1","state":{"on":{"value":true},"brightness":{"value":40},"hue":{"value":0},"sat":{"value":0},"colorMode":"ct","ct":{"value":4000}}}"#.utf8)
        XCTAssertEqual(try NanoleafInfo.read(plain).family, .essentials)
        XCTAssertEqual(try NanoleafInfo.read(plain).state.ct.value, 4000)

        // A bulb that omits its name still pairs, under a sensible default
        // label, rather than failing as unreadable.
        let noName = Data(#"{"serialNo":"B4","model":"NL75K1","state":{"on":{"value":false},"brightness":{"value":10},"hue":{"value":0},"sat":{"value":0},"colorMode":"ct"}}"#.utf8)
        XCTAssertEqual(try NanoleafInfo.read(noName).name, "Nanoleaf Essentials")

        // Out-of-range channels clamp rather than reject; missing ct defaults.
        let outOfRange = Data(#"{"name":"Lamp","serialNo":"B5","model":"NL75","state":{"on":{"value":true},"brightness":{"value":250},"hue":{"value":500},"sat":{"value":-3},"colorMode":"ct"}}"#.utf8)
        let clamped = try NanoleafInfo.read(outOfRange)
        XCTAssertEqual(clamped.state.brightness.value, 100)
        XCTAssertEqual(clamped.state.hue.value, 360)
        XCTAssertEqual(clamped.state.sat.value, 0)
        XCTAssertEqual(clamped.state.ct.value, 2700)

        // But a reading with no power, or no state at all, is genuinely
        // unreadable: inventing those would misrepresent the bulb, so the bulb
        // path throws exactly as the panel path does.
        let noPower = Data(#"{"name":"Lamp","serialNo":"B6","model":"NL75K1","state":{"brightness":{"value":40},"hue":{"value":0},"sat":{"value":0},"colorMode":"ct"}}"#.utf8)
        XCTAssertThrowsError(try NanoleafInfo.read(noPower), "a bulb that reports no power state is unreadable")
        let noState = Data(#"{"name":"Lamp","serialNo":"B7","model":"NL75K1"}"#.utf8)
        XCTAssertThrowsError(try NanoleafInfo.read(noState), "a bulb that reports no state is unreadable")

        // The tolerance is the bulb's alone: the same omissions through the
        // strict path (a direct decode, and the panel route of read) still
        // fail, so a malformed panel reading is never hidden.
        XCTAssertThrowsError(try JSONDecoder().decode(NanoleafInfo.self, from: bulb))
        let panel = Data(#"{"name":"Hall","serialNo":"S","model":"NL42","state":{"on":{"value":true},"brightness":{"value":55},"hue":{"value":210},"sat":{"value":90},"ct":{"value":0},"colorMode":"hs"}}"#.utf8)
        XCTAssertThrowsError(try NanoleafInfo.read(panel), "a Shapes reading with no effects and ct 0 is still unreadable")

        // The decode diagnostic names the failing field, never the URL or body.
        do {
            _ = try NanoleafInfo.read(noPower)
            XCTFail("expected an unreadable reading")
        } catch {
            XCTAssertEqual(NanoleafClient.decodeDiagnostic(error), "missing field state.on")
        }
    }

    @MainActor
    func testEssentialsBulbReportedStateReachesTheApp() async throws {
        let fixture = NanoleafFixture()
        fixture.essentials = true
        fixture.model = "NL75K1"
        let client = makeClient(fixture)
        let manager = makeManager(client)
        try await manager.pairNanoleaf(host: fixture.endpoint.host)
        let device = try XCTUnwrap(manager.devices.first)
        XCTAssertEqual(device.id, "nanoleaf:BULB123")
        XCTAssertEqual(device.nanoleafFamily, .essentials)
        XCTAssertTrue(device.isOn, "a lit bulb must reach the app as on, not invented off")
        XCTAssertEqual(device.brightness, 0.66, accuracy: 0.01)
        XCTAssertEqual(device.nanoleafEffects, [], "a bulb lists no wall effects")
        XCTAssertEqual(device.nanoleafAppearance?.colorMode, "hs")
        XCTAssertFalse(manager.isWhiteMode(device.id), "an hs-mode bulb is not in white mode")
        XCTAssertNil(NanoleafProductFamily.essentials.streamProtocol,
                     "a bulb must never open a panel external-control stream")
        client.pause()
    }

    @MainActor
    func testPairingClosedAndWrongModelNeverSave() async throws {
        let fixture = NanoleafFixture()
        let store = MemoryNanoleafCredentials()
        let client = makeClient(fixture, store: store)
        fixture.nextStatus = 403
        do { try await client.pair(endpoint: fixture.endpoint); XCTFail("Expected closed pairing window") }
        catch { XCTAssertEqual(error as? NanoleafError, .pairingWindowClosed) }
        XCTAssertTrue(store.pairings.isEmpty)
        fixture.model = "NL29"
        do { try await client.pair(endpoint: fixture.endpoint); XCTFail("Expected unsupported model") }
        catch { XCTAssertEqual(error as? NanoleafError, .unsupportedModel) }
        XCTAssertTrue(store.pairings.isEmpty)
    }

    @MainActor
    func testKeychainFailureDoesNotPublishPairedDevice() async throws {
        let fixture = NanoleafFixture()
        let store = MemoryNanoleafCredentials()
        store.failSaving = true
        let client = makeClient(fixture, store: store)
        client.onUpdate = { _, _ in XCTFail("Pairing was not saved") }
        do { try await client.pair(endpoint: fixture.endpoint); XCTFail("Expected save failure") }
        catch { XCTAssertEqual(error as? NanoleafError, .storageFailure) }
    }

    @MainActor
    func testStateCommandsUseJSONAndRefreshAfterSuccess() async throws {
        let fixture = NanoleafFixture()
        let client = makeClient(fixture)
        try await client.pair(endpoint: fixture.endpoint)
        let updated = expectation(description: "Confirmed state fetched")
        client.onUpdate = { _, info in
            XCTAssertTrue(info.state.on.value)
            XCTAssertEqual(info.state.brightness.value, 27)
            XCTAssertEqual(info.state.hue.value, 180)
            updated.fulfill()
        }
        client.setState("SHAPES123", ["on": ["value": true]])
        client.setState("SHAPES123", NanoleafProtocol.color(hue: 0.5, saturation: 1, brightness: 0.27))
        await fulfillment(of: [updated], timeout: 2)
        let puts = fixture.requests.filter { $0.httpMethod == "PUT" }
        XCTAssertEqual(puts.count, 1)
        XCTAssertEqual(puts.first?.value(forHTTPHeaderField: "Content-Type"), "application/json")
        XCTAssertEqual(puts.first?.url?.path, "/api/v1/testToken123/state")
    }

    @MainActor
    func testLatestFrameWinsAndEffectClearsQueuedColor() async throws {
        let fixture = NanoleafFixture()
        let client = makeClient(fixture)
        try await client.pair(endpoint: fixture.endpoint)
        for index in 0..<100 {
            client.setState("SHAPES123", NanoleafProtocol.color(hue: 0.25, saturation: 1, brightness: Double(index) / 100), transient: true)
        }
        client.selectEffect("SHAPES123", name: "Northern Lights")
        let updated = expectation(description: "Effect selected")
        client.onUpdate = { _, info in
            XCTAssertEqual(info.appearance.effect, "Northern Lights")
            XCTAssertEqual(info.state.brightness.value, 99)
            updated.fulfill()
        }
        await fulfillment(of: [updated], timeout: 2)
        let puts = fixture.requests.filter { $0.httpMethod == "PUT" }
        XCTAssertEqual(puts.count, 2)
        let body = try XCTUnwrap(puts.first?.httpBody)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
        XCTAssertNil(json["hue"])
        XCTAssertNil(json["sat"])
    }

    @MainActor
    func testAuthorizationFailureIsSpecificAndSanitized() async throws {
        let fixture = NanoleafFixture()
        let client = makeClient(fixture)
        try await client.pair(endpoint: fixture.endpoint)
        fixture.nextStatus = 401
        let failed = expectation(description: "Re-pair needed")
        client.onFailure = { serial, error in
            XCTAssertEqual(serial, "SHAPES123")
            XCTAssertEqual(error, .pairingRequired)
            XCTAssertFalse(error.localizedDescription.contains("testToken123"))
            failed.fulfill()
        }
        client.setState("SHAPES123", ["on": ["value": true]])
        await fulfillment(of: [failed], timeout: 2)
    }

    @MainActor
    func testPauseCancelsQueuedTraffic() async throws {
        let fixture = NanoleafFixture()
        let client = makeClient(fixture)
        try await client.pair(endpoint: fixture.endpoint)
        client.setState("SHAPES123", ["on": ["value": true]])
        client.pause()
        client.setState("SHAPES123", ["on": ["value": false]])
        try await Task.sleep(nanoseconds: 30_000_000)
        XCTAssertEqual(fixture.requests.count, 2)
    }

    @MainActor
    func testManagerRoutesControlsAndConfirmsNanoleafState() async throws {
        let fixture = NanoleafFixture()
        let client = makeClient(fixture)
        let manager = makeManager(client)
        try await manager.pairNanoleaf(host: fixture.endpoint.host)
        let device = try XCTUnwrap(manager.devices.first)
        XCTAssertEqual(device.id, "nanoleaf:SHAPES123")
        XCTAssertEqual(device.brand, .nanoleaf)
        XCTAssertEqual(device.kelvinRange, 1200...6500)
        manager.setPower(device, on: true)
        manager.setBrightness(device, value: 0.42)
        manager.setColor(device, color: Color(hue: 0.5, saturation: 1, brightness: 0.2))
        try await waitUntil { manager.commandPendingIDs.isEmpty }
        XCTAssertEqual(try fixture.info().state.brightness.value, 42)
        XCTAssertEqual(try fixture.info().state.hue.value, 180)
        XCTAssertNotEqual(manager.commandState(for: device.id).phase, .failed)
        manager.setKelvin(device, kelvin: 9000)
        try await waitUntil { manager.commandPendingIDs.isEmpty }
        XCTAssertEqual(device.kelvin, 6500)
        XCTAssertEqual(try fixture.info().state.ct.value, 6500)
        XCTAssertEqual(device.nanoleafAppearance?.colorMode, "ct")
        client.pause()
    }

    @MainActor
    func testExternalNativeEffectChangeIsVisibleUntilAcknowledged() async throws {
        let fixture = NanoleafFixture()
        let client = makeClient(fixture)
        defer { client.pause() }
        let manager = makeManager(client)
        try await manager.pairNanoleaf(host: fixture.endpoint.host)
        let device = try XCTUnwrap(manager.devices.first)
        XCTAssertEqual(manager.confirmedStates[device.id]?.nanoleafAppearance,
                       .init(colorMode: "hs"))
        XCTAssertFalse(manager.externallyChangedDeviceIDs.contains(device.id))

        fixture.setAppearance("effect", effect: "Northern Lights")
        client.refresh("SHAPES123")
        try await waitUntil {
            manager.confirmedStates[device.id]?.nanoleafAppearance?.effect == "Northern Lights"
        }

        XCTAssertTrue(manager.externallyChangedDeviceIDs.contains(device.id))
        XCTAssertEqual(manager.externalChanges[device.id]?.differences.map(\.field), [.mode])
        manager.acknowledgeExternalChange(deviceIDs: [device.id])
        XCTAssertFalse(manager.externallyChangedDeviceIDs.contains(device.id))
    }

    @MainActor
    func testASceneChosenElsewhereIsNamedAndCanBePutBack() async throws {
        let fixture = NanoleafFixture()
        let client = makeClient(fixture)
        defer { client.pause() }
        let manager = makeManager(client)
        try await manager.pairNanoleaf(host: fixture.endpoint.host)
        let device = try XCTUnwrap(manager.devices.first)
        manager.setPower(device, on: true)
        try await waitUntil { manager.commandPendingIDs.isEmpty }

        fixture.setAppearance("effect", effect: "Northern Lights")
        client.refresh("SHAPES123")
        try await waitUntil { manager.externalChanges[device.id] != nil }

        let change = try XCTUnwrap(manager.externalChanges[device.id])
        XCTAssertEqual(change.vendor, "Nanoleaf")
        XCTAssertEqual(change.evidence, .controllerScene(name: "Northern Lights"),
                       "The controller names its scene; it never names who started it")
        XCTAssertEqual(change.differences.first { $0.field == .mode }?.after,
                       "Scene \u{201C}Northern Lights\u{201D}")

        manager.overrideExternalChange(deviceIDs: [device.id])
        XCTAssertNil(manager.externalChanges[device.id])
        XCTAssertEqual(device.nanoleafAppearance, .init(colorMode: "hs"),
                       "Put back to the single colour the wall showed before the scene")
        XCTAssertTrue(manager.commandPendingIDs.contains(device.id))
    }

    @MainActor
    func testNativeEffectSurvivesScene() async throws {
        let fixture = NanoleafFixture()
        let client = makeClient(fixture)
        let manager = makeManager(client)
        try await manager.pairNanoleaf(host: fixture.endpoint.host)
        let device = try XCTUnwrap(manager.devices.first)
        manager.selectNanoleafEffect(device, name: "Northern Lights")
        try await waitUntil { manager.commandPendingIDs.isEmpty }
        let snap = DeviceSnapshot(isOn: true, brightness: 0.4, hue: 0.1, saturation: 1,
                                  nanoleafAppearance: device.nanoleafAppearance)
        let decoded = try JSONDecoder().decode(DeviceSnapshot.self, from: JSONEncoder().encode(snap))
        XCTAssertEqual(decoded.nanoleafAppearance?.effect, "Northern Lights")
        manager.setColor(device, color: .red)
        try await waitUntil { manager.commandPendingIDs.isEmpty }
        manager.applyScene(LightingScene(name: "Nanoleaf", snapshots: [device.id: decoded]))
        try await waitUntil { manager.commandPendingIDs.isEmpty }
        XCTAssertEqual(try fixture.info().appearance.effect, "Northern Lights")
        XCTAssertEqual(try fixture.info().state.brightness.value, 40)
        client.pause()
    }

    @MainActor
    func testNativeWhiteModeSurvivesScene() async throws {
        let fixture = NanoleafFixture()
        let client = makeClient(fixture)
        let manager = makeManager(client)
        try await manager.pairNanoleaf(host: fixture.endpoint.host)
        let device = try XCTUnwrap(manager.devices.first)
        let snap = DeviceSnapshot(isOn: true, brightness: 0.32, hue: 0.4, saturation: 1, kelvin: 1800,
                                  nanoleafAppearance: .init(colorMode: "ct"))
        manager.applyScene(LightingScene(name: "Warm Shapes", snapshots: [device.id: snap]))
        try await waitUntil { manager.commandPendingIDs.isEmpty }
        XCTAssertEqual(try fixture.info().state.ct.value, 1800)
        XCTAssertEqual(try fixture.info().state.brightness.value, 32)
        XCTAssertTrue(manager.isWhiteMode(device.id))
        client.pause()
    }

    @MainActor
    func testNanoleafMusicUsesOwnRateLimitedTransport() async throws {
        let fixture = NanoleafFixture()
        let client = makeClient(fixture)
        let manager = makeManager(client)
        try await manager.pairNanoleaf(host: fixture.endpoint.host)
        let descriptor = try XCTUnwrap(manager.musicFixtureDescriptors(in: .all).first)
        XCTAssertEqual(descriptor.transport, .nanoleafLAN)
        XCTAssertEqual(descriptor.segmentCount, 0) // No layout reported, so the whole controller.
        XCTAssertEqual(MusicLightingRenderer.minimumInterval(for: .nanoleafLAN), 0.2)
        client.pause()
    }

    func testOldScenesDecodeAndExportsDoNotContainPairing() throws {
        let old = Data(#"{"isOn":true,"brightness":0.4,"hue":0.5,"saturation":1}"#.utf8)
        XCTAssertNil(try JSONDecoder().decode(DeviceSnapshot.self, from: old).nanoleafAppearance)
        let state = PersistedApplicationState()
        let store = PersistenceStore(fileURL: URL(fileURLWithPath: "/unused-nanoleaf-test.json"))
        let export = String(decoding: try store.exportConfiguration(from: state), as: UTF8.self)
        XCTAssertFalse(export.contains("auth_token"))
        XCTAssertFalse(export.contains("testToken123"))
    }

    func testEndpointRejectsLoopbackLinkLocalAndPublicHosts() throws {
        for forbidden in ["127.0.0.1", "127.0.1.1", "localhost", "sub.localhost", "::1", "0.0.0.0", "169.254.169.254", "8.8.8.8", "example.com"] {
            XCTAssertFalse(NanoleafEndpoint.isPermittedLocalOrLANHost(forbidden), "Must reject \(forbidden)")
            XCTAssertThrowsError(try NanoleafEndpoint(host: forbidden))
        }
        for allowed in ["192.168.1.42", "10.0.0.5", "172.16.0.9", "192.0.2.44", "fd00::1", "fe80::1", "nanoleaf-shapes.local", "studio.lan"] {
            XCTAssertTrue(NanoleafEndpoint.isPermittedLocalOrLANHost(allowed), "Must allow \(allowed)")
            XCTAssertNoThrow(try NanoleafEndpoint(host: allowed))
        }
    }

    @MainActor
    private func makeClient(_ fixture: NanoleafFixture, store: MemoryNanoleafCredentials = MemoryNanoleafCredentials()) -> NanoleafClient {
        NanoleafURLProtocol.fixture = fixture
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [NanoleafURLProtocol.self]
        // No event stream, a recording datagram sender and a fixed resolver:
        // nothing here may reach the network or a physical controller.
        return NanoleafClient(credentials: store, session: URLSession(configuration: configuration),
                              listensForEvents: false, datagrams: RecordingDatagrams(),
                              resolver: FixedResolver(address: "192.0.2.44"))
    }

    @MainActor
    private func makeManager(_ client: NanoleafClient) -> LightManager {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent("state.json")
        addTeardownBlock { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        return LightManager(persistenceStore: PersistenceStore(fileURL: file), nanoleafClient: client)
    }

    @MainActor
    private func waitUntil(_ predicate: () -> Bool) async throws {
        for _ in 0..<200 {
            if predicate() { return }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTFail("Timed out waiting for Nanoleaf command confirmation")
    }
}

private final class MemoryNanoleafCredentials: NanoleafCredentialStoring {
    var pairings: [NanoleafPairing] = []
    var failSaving = false
    func load() throws -> [NanoleafPairing] { pairings }
    func save(_ pairings: [NanoleafPairing]) throws {
        if failSaving { throw NanoleafError.storageFailure }
        self.pairings = pairings
    }
}

private final class NanoleafFixture {
    let endpoint = try! NanoleafEndpoint(host: "shapes.local")
    private let lock = NSLock()
    private var recorded: [URLRequest] = []
    private var state: [String: Any] = ["on": ["value": false], "brightness": ["value": 80],
                                       "hue": ["value": 20], "sat": ["value": 80],
                                       "ct": ["value": 3500], "colorMode": "hs"]
    private var effect = "*Solid*"
    var model = "NL42"
    /// When set, `data()` emits a single-emitter Essentials bulb reading: its
    /// own serial, no `effects` block at all, and a `ct` of 0 (what a bulb in
    /// a colour mode reports). A panel decode rejects this; the bulb path must
    /// accept it.
    var essentials = false
    var nextStatus: Int?
    var requests: [URLRequest] { lock.lock(); defer { lock.unlock() }; return recorded }

    func setAppearance(_ mode: String, effect: String) {
        lock.lock(); defer { lock.unlock() }
        state["colorMode"] = mode
        self.effect = effect
    }

    private func data() throws -> Data {
        if essentials {
            // A lit single-emitter bulb: every required channel present, but no
            // `ct` and no `effects` block — the omissions the bulb path must
            // tolerate without inventing power or colour.
            let bulbState: [String: Any] = ["on": ["value": true], "brightness": ["value": 66],
                                            "hue": ["value": 120], "sat": ["value": 100], "colorMode": "hs"]
            return try JSONSerialization.data(withJSONObject: ["name": "Lamp", "serialNo": "BULB123",
                                                               "model": model, "state": bulbState])
        }
        return try JSONSerialization.data(withJSONObject: ["name": "Shapes", "serialNo": "SHAPES123", "model": model,
                                                     "state": state, "effects": ["select": effect, "effectsList": ["Northern Lights", "Forest"]]])
    }

    func info() throws -> NanoleafInfo {
        lock.lock(); defer { lock.unlock() }
        return try JSONDecoder().decode(NanoleafInfo.self, from: data())
    }

    func respond(_ request: URLRequest) throws -> (Int, Data) {
        lock.lock(); defer { lock.unlock() }
        var recordedRequest = request
        if let stream = request.httpBodyStream {
            stream.open(); defer { stream.close() }
            var data = Data()
            var buffer = [UInt8](repeating: 0, count: 1024)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count <= 0 { break }
                data.append(contentsOf: buffer.prefix(count))
            }
            recordedRequest.httpBody = data
        }
        recorded.append(recordedRequest)
        if let code = nextStatus { nextStatus = nil; return (code, Data()) }
        if request.httpMethod == "POST" { return (200, Data(#"{"auth_token":"testToken123"}"#.utf8)) }
        if request.httpMethod == "PUT", let body = recordedRequest.httpBody,
           let json = try JSONSerialization.jsonObject(with: body) as? [String: Any] {
            if let select = json["select"] as? String { effect = select; state["colorMode"] = "effect" }
            else {
                state.merge(json) { _, new in new }
                if json["hue"] != nil { state["colorMode"] = "hs"; effect = "*Solid*" }
                if json["ct"] != nil { state["colorMode"] = "ct"; effect = "*Solid*" }
            }
            return (204, Data())
        }
        return (200, try data())
    }
}

private final class NanoleafURLProtocol: URLProtocol {
    static var fixture: NanoleafFixture!
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        do {
            let (status, data) = try Self.fixture.respond(request)
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
    override func stopLoading() {}
}
