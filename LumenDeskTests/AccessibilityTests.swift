import SwiftUI
import XCTest
@testable import LumenDesk

/// Contrast, touch sizes and the ranges a control offers. (LD-14, LD-28)
final class AccessibilityTests: XCTestCase {
    private typealias RGB = (r: Double, g: Double, b: Double)

    private func rgb(_ color: Color) -> RGB {
        let c = color.rgbComponents
        return (c.r, c.g, c.b)
    }

    private func over(_ top: RGB, _ bottom: RGB, _ alpha: Double) -> RGB {
        (top.r * alpha + bottom.r * (1 - alpha), top.g * alpha + bottom.g * (1 - alpha), top.b * alpha + bottom.b * (1 - alpha))
    }

    private func luminance(_ c: RGB) -> Double {
        func linear(_ v: Double) -> Double { v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        return 0.2126 * linear(c.r) + 0.7152 * linear(c.g) + 0.0722 * linear(c.b)
    }

    private func contrast(_ a: RGB, _ b: RGB) -> Double {
        let (hi, lo) = (max(luminance(a), luminance(b)), min(luminance(a), luminance(b)))
        return (hi + 0.05) / (lo + 0.05)
    }

    // MARK: LD-28

    func testEveryButtonLegendReadsAtRestPressedAndSelectedOnEverySurface() {
        let surfaces: [(String, Color)] = [("stage", Polar.stage), ("deck", Polar.deck), ("desk", Polar.desk),
                                           ("raised", Polar.raised), ("raisedHi", Polar.raisedHi)]
        // How much of the surface shows through each fill. Only the selected
        // one is a tint; the others are solid.
        for kind in PolarButtonStyle.Kind.allCases {
            let alpha = kind == .selected ? 0.22 : 1
            let fill = rgb(kind == .selected ? Polar.accent : kind.fill)
            for (name, surface) in surfaces {
                for pressed in [1, PolarButtonStyle.pressedFillOpacity] {
                    let ground = over(fill, rgb(surface), alpha * pressed)
                    let ratio = contrast(rgb(kind.legend), ground)
                    XCTAssertGreaterThanOrEqual(ratio, 4.5, "\(kind) on \(name)\(pressed < 1 ? ", pressed" : ""): \(ratio)")
                }
            }
        }
    }

    func testWhiteNeverSitsOnTheLightAccent() {
        XCTAssertLessThan(contrast(rgb(.white), rgb(Polar.accent)), 4.5, "Why the accent is not a fill")
        XCTAssertGreaterThanOrEqual(contrast(rgb(.white), rgb(Polar.accentFill)), 4.5)
    }

    func testStatusTextReadsOnItsOwnTint() {
        for status in RoomCanvasStatus.allCases {
            let color = rgb(status.color)
            for surface in [Polar.stage, Polar.desk] {
                XCTAssertGreaterThanOrEqual(contrast(color, over(color, rgb(surface), 0.11)), 4.5, "\(status)")
            }
        }
        for surface in [Polar.stage, Polar.deck, Polar.desk, Polar.raised] {
            XCTAssertGreaterThanOrEqual(contrast(rgb(Polar.meter), rgb(surface)), 4.5)
        }
    }

    func testStatusNeverRestsOnColourAlone() {
        for status in RoomCanvasStatus.allCases {
            XCTAssertFalse(status.title.isEmpty)
            XCTAssertFalse(status.symbol.isEmpty)
        }
        XCTAssertEqual(Set(RoomCanvasStatus.allCases.map(\.symbol)).count, RoomCanvasStatus.allCases.count)
    }

    func testEveryTypeSizeHasATextStyleThatScales() {
        XCTAssertEqual(Font.TextStyle.polar(nearest: 11), .caption2)
        XCTAssertEqual(Font.TextStyle.polar(nearest: 12), .caption)
        XCTAssertEqual(Font.TextStyle.polar(nearest: 13), .footnote)
        XCTAssertEqual(Font.TextStyle.polar(nearest: 17), .body)
        XCTAssertEqual(Font.TextStyle.polar(nearest: 28), .title)
        XCTAssertEqual(Font.TextStyle.polar(nearest: 40), .largeTitle)
    }

    func testAToolRowWrapsInsteadOfRunningOff() {
        let flow = PolarFlow(spacing: 8, lineSpacing: 4)
        let sizes = [60.0, 60, 60, 60, 300].map { CGSize(width: $0, height: 44) }
        XCTAssertEqual(flow.lines(in: 320, sizes: sizes).map(\.items), [[0, 1, 2, 3], [4]])
        XCTAssertEqual(flow.lines(in: 140, sizes: sizes).map(\.items), [[0, 1], [2, 3], [4]])
        XCTAssertEqual(flow.lines(in: .infinity, sizes: sizes).map(\.items), [[0, 1, 2, 3, 4]])
        XCTAssertTrue(flow.lines(in: 320, sizes: []).isEmpty)
        for line in flow.lines(in: 320, sizes: sizes) { XCTAssertLessThanOrEqual(line.width, 320) }
    }

    func testDefaultPlacesLeaveEveryLightItsOwnTouchArea() {
        // The room picture inside a 320-point screen: page and stage insets
        // off the width, and the height a room of that size is given.
        for count in [1, 2, 3, 4, 5, 6, 7, 8, 12, 20] {
            let height = RoomWorkspaceLayout.compactHeight(count: count, height: 500, reserved: 370)
            let travel = height - 2 * RoomWorkspaceLayout.verticalInset(height: height, condensed: true)
            let points = PlanLayout.defaultAnchors(count: count).map { CGPoint(x: $0.x * 220, y: $0.y * travel) }
            XCTAssertEqual(points.count, count)
            for i in points.indices {
                XCTAssertTrue((0...220).contains(points[i].x) && (0...travel).contains(points[i].y), "\(count): \(points[i])")
                for j in points.indices where j > i {
                    let apart = max(abs(points[i].x - points[j].x), abs(points[i].y - points[j].y))
                    XCTAssertGreaterThanOrEqual(apart, 43.9, "\(count) lights: \(i) and \(j) overlap")
                }
            }
        }
    }

    /// Names are drawn only where they don't land on each other. 277 is what a
    /// 375-point iPhone leaves the picture.
    func testNamesLeaveThePictureBeforeTheyOverlap() {
        func isDense(_ names: [String], width: CGFloat = 277, height: CGFloat = 196, labelWidth: CGFloat = 72) -> Bool {
            let places = PlanLayout.defaultAnchors(count: names.count)
            return DirectionARoomField.isDense(zip(names, places).map { name, place in
                .init(center: CGPoint(x: place.x * width, y: place.y * height), name: name, output: "55%", maxWidth: labelWidth)
            })
        }
        XCTAssertFalse(isDense(["Bedside"]))
        XCTAssertFalse(isDense(["Bedside", "Lamp", "Shelf", "Desk"]))
        let sampleRoom = ["Luna Lamp", "Desk COB Strip", "Window Wash", "Shelf String Lights",
                          "Floor Lamp", "Corner Uplighter", "Studio Shapes"]
        // Strips and panels get a wider label than a bulb's 72.
        XCTAssertTrue(isDense(sampleRoom, height: 256, labelWidth: 84), "Seven names don't fit an iPhone")
        XCTAssertFalse(isDense(sampleRoom, width: 440, height: 256, labelWidth: 84))
        XCTAssertTrue(isDense((1...20).map(String.init), width: 440, height: 336))
        // Dragged on top of each other, two are already too many.
        XCTAssertTrue(DirectionARoomField.isDense([
            .init(center: CGPoint(x: 100, y: 100), name: "Bedside", output: "55%"),
            .init(center: CGPoint(x: 120, y: 110), name: "Lamp", output: "55%")
        ]))
    }

    // MARK: LD-14

    func testEachModelOffersOnlyTheWhitesItHas() {
        XCTAssertEqual(LightTemperature.range(brand: .nanoleaf, sku: "NL42", productID: nil), 1_200...6_500)
        XCTAssertEqual(LightTemperature.range(brand: .govee, sku: "H60B0", productID: nil), 2_700...6_500)
        XCTAssertEqual(LightTemperature.range(brand: .govee, sku: "H619A", productID: nil), 2_500...9_000)
        XCTAssertEqual(LightTemperature.range(brand: .lifx, sku: nil, productID: 219), 1_500...9_000)
        XCTAssertEqual(LightTemperature.range(brand: .lifx, sku: nil, productID: 50), 1_500...4_000)
        XCTAssertEqual(LightTemperature.range(brand: .lifx, sku: nil, productID: nil), LightTemperature.standard)
    }

    func testAMixedGroupIsHeldToWhatEveryLightCanShowAndSaysWho() {
        let shared = LightTemperature.shared(by: [("Lamp", 2_500...9_000), ("Hexagons", 1_200...6_500)])
        XCTAssertEqual(shared.range, 2_500...6_500)
        XCTAssertEqual(shared.note?.contains("Hexagons"), true)
        XCTAssertNil(LightTemperature.shared(by: [("A", 2_500...9_000), ("B", 2_500...9_000)]).note)
        XCTAssertNil(LightTemperature.shared(by: [("Filament", 2_200...2_200)]).range)
        XCTAssertNil(LightTemperature.shared(by: []).range)
    }

    @MainActor
    func testANanoleafWallIsNeverPromisedNineThousandKelvin() async throws {
        let rig = LightRig()
        let lamp = try await rig.addLIFX("Lamp")
        let wall = LightDevice(id: "nanoleaf:1", brand: .nanoleaf, backendID: "1", name: "Wall", address: "192.0.2.80", sku: "NL42")
        rig.manager.upsert(wall)
        rig.manager.setKelvin(deviceIDs: [lamp.id, wall.id], kelvin: 9_000)
        XCTAssertEqual(lamp.kelvin, 9_000)
        XCTAssertEqual(wall.kelvin, 6_500)
    }
}
