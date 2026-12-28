import Foundation

/// The white points each model can really show, so a control never offers a
/// number the light will quietly round to something else.
enum LightTemperature {
    /// LIFX colour lights without an entry below, and Govee lights: neither
    /// reports its own range over the LAN.
    static let standard: ClosedRange<Int> = 2_500...9_000

    /// LIFX product IDs whose range is not 2,500–9,000 K, from LIFX's public
    /// product registry (github.com/LIFX/products). Later firmware widens some
    /// of them; LumenDesk does not read the firmware version, so this is the
    /// range every one of them honours.
    private static let lifx: [(range: ClosedRange<Int>, products: Set<UInt32>)] = [
        (1_500...9_000, [72, 117, 118, 119, 120, 121, 122, 123, 124, 125, 126, 129, 130, 131, 132,
                         135, 136, 137, 138, 141, 142, 143, 144, 151, 152, 153, 154, 155, 156, 161,
                         162, 163, 164, 165, 166, 167, 168, 169, 170, 171, 172, 173, 174, 175, 176,
                         177, 178, 179, 180, 181, 182, 185, 186, 187, 188, 201, 202, 203, 204, 205,
                         206, 213, 214, 215, 216, 217, 218, 219, 220, 221, 222, 223, 224, 225, 259,
                         260, 261, 262, 263, 264, 265, 266, 267, 268, 269, 270, 271, 272, 273, 274,
                         275, 276, 279, 280, 281, 282, 283]),
        (1_500...4_000, [50, 60, 113, 114]),
        (2_200...6_500, [67, 81, 96]),
        (2_500...6_500, [207, 208]),
        (2_700...6_500, [10, 11, 15, 18, 19, 191, 192, 211, 300]),
        (2_000...2_000, [85, 101]),
        (2_200...2_200, [82, 86, 100, 102]),
        (2_700...2_700, [12, 13, 51, 54, 61, 66, 87, 88, 127, 128, 133, 134])
    ]

    static func range(brand: LightDevice.Brand, sku: String?, productID: UInt32?) -> ClosedRange<Int> {
        switch brand {
        case .nanoleaf:
            return 1_200...6_500
        case .lifx:
            guard let productID else { return standard }
            return lifx.first { $0.products.contains(productID) }?.range ?? standard
        case .govee:
            // The Uplighter's sections take 2,700–6,500 K.
            return sku?.uppercased() == "H60B0" ? GoveeProtocol.uplighterKelvinRange : standard
        }
    }

    /// A white point every selected light can show, and which lights narrow it.
    struct Shared: Equatable {
        /// Nil when no single white point suits them all.
        let range: ClosedRange<Int>?
        /// One sentence on the limit. Nil when every light has the same range.
        let note: String?
    }

    static func shared(by lights: [(name: String, range: ClosedRange<Int>)]) -> Shared {
        guard let first = lights.first else { return Shared(range: nil, note: nil) }
        let lower = lights.map(\.range.lowerBound).max() ?? first.range.lowerBound
        let upper = lights.map(\.range.upperBound).min() ?? first.range.upperBound
        guard lower < upper else {
            return Shared(range: nil, note: lights.count == 1
                ? "\(first.name) has one fixed white, \(label(first.range.lowerBound))."
                : "These lights share no white point. Set them one at a time.")
        }
        let range = lower...upper
        guard lights.contains(where: { $0.range != range }) else { return Shared(range: range, note: nil) }
        // Name whoever sets the limit, so the way past it is obvious.
        let limiting = lights.filter { $0.range.lowerBound == lower || $0.range.upperBound == upper }
            .filter { light in lights.contains { $0.range != light.range } }
        let names = limiting.prefix(2).map(\.name).joined(separator: " and ")
        let more = limiting.count > 2 ? " and \(limiting.count - 2) more" : ""
        return Shared(range: range,
                      note: "Limited to \(label(range)), which every selected light can show. \(names)\(more) set\(limiting.count == 1 ? "s" : "") the limit.")
    }

    static func label(_ kelvin: Int) -> String { "\(kelvin) K" }
    static func label(_ range: ClosedRange<Int>) -> String { "\(range.lowerBound)\u{2013}\(range.upperBound) K" }
}

extension LightDevice {
    var temperatureRange: ClosedRange<Int> {
        LightTemperature.range(brand: brand, sku: sku, productID: productID)
    }

    var kelvinRange: ClosedRange<Double> {
        Double(temperatureRange.lowerBound)...Double(temperatureRange.upperBound)
    }
}
