import SwiftUI

// MARK: - Polar Instrument tokens
//
// Source of truth: the Polar Instrument design system (stage #070B14,
// desk #0F1624, accent #4F8CFF, mint #2EE6A6, chalk #EEF3FB; SF Pro Rounded
// display, SF Pro Text UI, SF Mono numerics). Every other colour or type
// decision in the app should resolve to a name in this file. `Lumen` in
// `Theme.swift` re-exports these under the app's older semantic names.

enum Polar {
    // Surfaces, deepest first.
    /// App canvas and the Room Stage floor.
    static let stage = Color(hex: 0x070B14)
    /// Sidebar and window chrome, one step up from the stage.
    static let deck = Color(hex: 0x0B111D)
    /// Panels, header bars and sheets.
    static let desk = Color(hex: 0x0F1624)
    /// Cards and control wells.
    static let raised = Color(hex: 0x182234)
    /// Selected or hovered cards.
    static let raisedHi = Color(hex: 0x1D2A42)
    /// Stage geometry: grid and room walls.
    static let wall = Color(hex: 0x243044)

    // Rules.
    static let ruleSoft = Color(hex: 0x1C2638)
    static let rule = Color(hex: 0x2A3850)

    // Text.
    /// Primary text.
    static let chalk = Color(hex: 0xEEF3FB)
    /// Secondary text (AA on stage and desk).
    static let meter = Color(hex: 0xA3B6CE)

    // Action and identity.
    /// Focus, tints and accent text. Too light to carry white text (3.2:1),
    /// so filled actions use `accentFill`.
    static let accent = Color(hex: 0x4F8CFF)
    /// The accent as a fill under white text: 4.8:1, and more when pressed.
    static let accentFill = Color(hex: 0x2E6BE6)
    /// The fill under a destructive action's `attention` text, 5.7:1.
    static let attentionFill = Color(hex: 0x291620)
    /// Secondary accent and the success glow.
    static let mint = Color(hex: 0x2EE6A6)
    /// Selection ring.
    static let select = Color(hex: 0x7EB6FF)
    /// Supporting hues for room identity dots and charts.
    static let violet = Color(hex: 0xA78BFA)
    static let coral = Color(hex: 0xFF8C6B)
    static let amber = Color(hex: 0xF5B84B)

    // Status. Always shipped with a symbol and a word.
    static let confirm = mint
    static let pending = Color(hex: 0xF5C542)
    static let changed = Color(hex: 0x8B9BB4)
    static let attention = Color(hex: 0xFF5D6C)

    /// Stable identity colour for the n-th room in the sidebar.
    static func roomTint(_ index: Int) -> Color {
        let tints = [accent, mint, violet, amber, coral, select]
        return tints[((index % tints.count) + tints.count) % tints.count]
    }

    // Radii.
    static let radiusSmall: CGFloat = 8
    static let radiusCard: CGFloat = 14
    static let radiusPanel: CGFloat = 18
    static let radiusStage: CGFloat = 20
}

/// The 4-point spacing scale used by Polar layouts.
enum PolarSpacing {
    static let xxs: CGFloat = 4
    static let xs: CGFloat = 8
    static let sm: CGFloat = 12
    static let md: CGFloat = 16
    static let lg: CGFloat = 20
    static let xl: CGFloat = 24
    static let xxl: CGFloat = 32
    /// Gutter around the Room Stage and light-page panels.
    static let page: CGFloat = 20
}

/// Touch sizes. Zero on the desktop, where a pointer needs no padding and rows
/// keep their own density.
enum PolarTouch {
    #if os(iOS)
    static let minimum: CGFloat = 44
    #else
    static let minimum: CGFloat = 0
    #endif
}

extension Color {
    static let polarStage = Polar.stage
    static let polarDeck = Polar.deck
    static let polarDesk = Polar.desk
    static let polarRaised = Polar.raised
    static let polarWall = Polar.wall
    static let polarChalk = Polar.chalk
    static let polarMeter = Polar.meter
    static let polarAccent = Polar.accent
    static let polarMint = Polar.mint
    static let polarSelect = Polar.select
    static let polarPending = Polar.pending
    static let polarChanged = Polar.changed
    static let polarAttention = Polar.attention
}

extension Font {
    /// SF Pro Rounded — titles, room names, light names.
    static func polarDisplay(_ size: CGFloat, weight: Font.Weight = .semibold) -> Font {
        polar(size, weight: weight, design: .rounded)
    }

    /// SF Pro Text — body, labels, chrome.
    static func polarUI(_ size: CGFloat = 13, weight: Font.Weight = .regular) -> Font {
        polar(size, weight: weight, design: .default)
    }

    /// SF Mono — Kelvin, percentages, zone and segment numbers.
    static func polarMono(_ size: CGFloat = 12, weight: Font.Weight = .medium) -> Font {
        polar(size, weight: weight, design: .monospaced)
    }

    /// Small uppercase section captions ("ROOMS", "SELECTION").
    static var polarCaption: Font { polarUI(11, weight: .semibold) }

    /// On the desktop the size is exact. On iOS it picks the text style drawn
    /// at that size by default, so everything follows the text size chosen in
    /// Settings.
    private static func polar(_ size: CGFloat, weight: Font.Weight, design: Font.Design) -> Font {
        #if os(iOS)
        return .system(TextStyle.polar(nearest: size), design: design).weight(weight)
        #else
        return .system(size: size, weight: weight, design: design)
        #endif
    }
}

extension Font.TextStyle {
    /// The text style whose default size is closest to `size`.
    static func polar(nearest size: CGFloat) -> Font.TextStyle {
        switch size {
        case ..<11.5: return .caption2     // 11
        case ..<12.5: return .caption      // 12
        case ..<14: return .footnote       // 13
        case ..<15.5: return .subheadline  // 15
        case ..<16.5: return .callout      // 16
        case ..<18.5: return .body         // 17
        case ..<21: return .title3         // 20
        case ..<25: return .title2         // 22
        case ..<31: return .title          // 28
        default: return .largeTitle        // 34
        }
    }
}
