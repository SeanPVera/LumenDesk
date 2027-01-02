import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

// MARK: - Polar Instrument shared components
//
// The reusable pieces every Polar screen is assembled from: the glowing orb
// that stands for a fixture, instrument controls (slider and dial) with SF
// Mono readouts, a segment strip for zoned fixtures, panel cards and status
// pills. None of these talk to LightManager; callers pass values and
// bindings, so the same control drives live lights, Look drafts and demos.

// MARK: Orb

/// What kind of fixture an orb stands for. Every fixture is drawn as the
/// same round, glowing orb; the kind only picks the small model glyph inside.
enum OrbSilhouette: Equatable {
    case bulb       // single emitter: LIFX colour bulbs
    case matrix     // LIFX Luna
    case strip      // COB and RGBIC tape
    case curtain    // curtain columns
    case bars       // Glide light bars
    case lamp       // multi-zone floor lamp
    case pods       // string pods
    case panels     // Nanoleaf hexagons

    /// The glyph stays readable even when the emitter is off.
    var glyph: String? {
        switch self {
        case .bulb: return "lightbulb.fill"
        case .matrix: return "circle.grid.3x3.fill"
        case .strip: return "line.3.horizontal"
        case .curtain: return "rectangle.split.3x1"
        case .bars: return "chart.bar.fill"
        case .lamp: return "lamp.floor.fill"
        case .pods: return "ellipsis"
        case .panels: return "hexagon.fill"
        }
    }
}

/// A regular, flat-topped hexagon.
struct PolarHexagon: Shape {
    func path(in rect: CGRect) -> Path {
        let w = rect.width
        var path = Path()
        path.move(to: CGPoint(x: rect.minX + w * 0.25, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.minX + w * 0.75, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
        path.addLine(to: CGPoint(x: rect.minX + w * 0.75, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX + w * 0.25, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.midY))
        path.closeSubpath()
        return path
    }
}

/// A fixture drawn as light: a round, lit core in the fixture's colour and a
/// soft circular glow whose reach and strength follow its level. Off
/// fixtures keep an unlit glass core so the stage still reads as a room.
///
/// The glow is built only from radial gradients inside circles (no
/// `.shadow`), so it never picks up a square edge from layer bounds.
struct GlowingOrb: View {
    var color: Color
    var level: Double
    var isOn: Bool
    var silhouette: OrbSilhouette = .bulb
    /// Diameter of the core, in points.
    var size: CGFloat = 44
    var selected: Bool = false
    var stale: Bool = false
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    @Environment(\.colorSchemeContrast) private var contrast
    @AppStorage(AppPreferenceKey.subduedLighting) private var subdued = false
    var showsLevel = false

    private var lit: Bool { isOn && !stale }
    private var clampedLevel: Double { min(max(level, 0), 1) }

    var body: some View {
        ZStack {
            if lit && !subdued && !reduceTransparency && contrast != .increased {
                // Wide, faint room glow.
                Circle()
                    .fill(RadialGradient(
                        colors: [color.opacity(0.42 * (0.35 + clampedLevel * 0.65)),
                                 color.opacity(0)],
                        center: .center,
                        startRadius: size * 0.35,
                        endRadius: size * (1.25 + clampedLevel * 0.75)
                    ))
                    .frame(width: size * 4.2, height: size * 4.2)
                    .allowsHitTesting(false)
                // Tight halo hugging the core.
                Circle()
                    .fill(RadialGradient(
                        colors: [color.opacity(0.55 * (0.4 + clampedLevel * 0.6)), color.opacity(0)],
                        center: .center,
                        startRadius: size * 0.42,
                        endRadius: size * 0.9
                    ))
                    .frame(width: size * 1.8, height: size * 1.8)
                    .allowsHitTesting(false)
            }
            Circle()
                .fill(lit
                      ? AnyShapeStyle(RadialGradient(
                            colors: [color.mixed(with: .white, amount: 0.76), color.mixed(with: .white, amount: 0.25),
                                     color.mixed(with: .black, amount: 0.12)],
                            center: UnitPoint(x: 0.38, y: 0.32),
                            startRadius: 0,
                            endRadius: size * 0.7))
                      : AnyShapeStyle(Polar.raised))
                .overlay(Circle().stroke(Color.white.opacity(lit ? 0.18 : 0.10), lineWidth: 1))
                .frame(width: size, height: size)
                .opacity(lit ? 0.6 + clampedLevel * 0.4 : 1)
            if size >= 26 {
                emitter
                    .foregroundStyle(lit ? Polar.stage : Polar.meter)
            }
            if showsLevel {
                Circle()
                    .stroke(Color.white.opacity(0.28), lineWidth: 1)
                    .frame(width: size + 7, height: size + 7)
                Circle()
                    .trim(from: 0, to: lit ? CGFloat(clampedLevel) : 0)
                    .stroke(.white, style: StrokeStyle(lineWidth: 2.2, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .frame(width: size + 7, height: size + 7)
            }
            if selected {
                Circle()
                    .stroke(Polar.stage.opacity(0.7), lineWidth: 4)
                    .frame(width: size + 16, height: size + 16)
                Circle()
                    .stroke(Color.white, lineWidth: 2)
                    .frame(width: size + 16, height: size + 16)
            }
        }
        .frame(width: size + 18, height: size + 18)
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private var emitter: some View {
        switch silhouette {
        case .panels:
            ZStack {
                ForEach(0..<7, id: \.self) { cell in
                    PolarHexagon()
                        .frame(width: size * 0.19, height: size * 0.16)
                        .offset(y: cell == 0 ? 0 : size * 0.19)
                        .rotationEffect(.degrees(Double(cell) * 60))
                }
            }
        case .strip:
            Capsule().frame(width: size * 0.68, height: size * 0.11)
        default:
            Image(systemName: silhouette.glyph ?? "lightbulb.fill")
                .font(.system(size: size * 0.48, weight: .medium))
        }
    }
}

extension Color {
    /// Linear sRGB mix, used for highlights on lit surfaces.
    func mixed(with other: Color, amount: Double) -> Color {
        let a = self.rgbComponents
        let b = other.rgbComponents
        let t = min(max(amount, 0), 1)
        return Color(.sRGB,
                     red: a.r + (b.r - a.r) * t,
                     green: a.g + (b.g - a.g) * t,
                     blue: a.b + (b.b - a.b) * t,
                     opacity: 1)
    }

}

// MARK: Panel cards

/// The Polar card: desk fill, a soft rule and generous radius. `glow` lays a
/// faint coloured halo under hero panels that show a lit fixture.
struct PolarPanelModifier: ViewModifier {
    @AppStorage(AppPreferenceKey.subduedLighting) private var subdued = false
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    var fill: Color = Polar.desk
    var radius: CGFloat = Polar.radiusPanel
    var glow: Color? = nil
    var padding: CGFloat? = PolarSpacing.md

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return content
            .padding(padding ?? 0)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(shape.fill(fill))
            .overlay(shape.stroke(Polar.rule.opacity(0.9), lineWidth: 1))
            .shadow(color: (glow ?? .clear).opacity(subdued || reduceTransparency ? 0 : 0.28), radius: 26)
    }
}

extension View {
    func polarPanel(fill: Color = Polar.desk, radius: CGFloat = Polar.radiusPanel,
                    glow: Color? = nil, padding: CGFloat? = PolarSpacing.md) -> some View {
        modifier(PolarPanelModifier(fill: fill, radius: radius, glow: glow, padding: padding))
    }
}

/// Uppercase section caption: "ROOMS", "SELECTION", "CURTAIN · 20 COLUMNS".
struct PolarSectionLabel: View {
    let text: String
    var color: Color = Polar.meter

    init(_ text: String, color: Color = Polar.meter) {
        self.text = text
        self.color = color
    }

    var body: some View {
        Text(text.uppercased())
            .font(.polarCaption)
            .tracking(1.1)
            .foregroundStyle(color)
            .accessibilityAddTraits(.isHeader)
    }
}

/// Status pill: symbol + word + colour, never colour alone.
struct PolarStatusPill: View {
    let title: String
    let symbol: String
    let color: Color

    var body: some View {
        Label(title, systemImage: symbol)
            .font(.polarUI(12, weight: .semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(color.opacity(0.12), in: Capsule())
            .overlay(Capsule().stroke(color.opacity(0.55), lineWidth: 1))
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Status: \(title)")
    }
}

// MARK: Buttons

/// Polar keys. `.prominent` is the electric-blue primary, `.quiet` a raised
/// well, `.selected` the blue-tinted state used by segmented choices.
struct PolarButtonStyle: ButtonStyle {
    enum Kind: CaseIterable {
        case prominent, quiet, selected, danger

        var fill: Color {
            switch self {
            case .prominent: return Polar.accentFill
            case .quiet: return Polar.raised
            case .selected: return Polar.accent.opacity(0.22)
            case .danger: return Polar.attentionFill
            }
        }

        var legend: Color {
            switch self {
            case .prominent: return Color.white
            case .quiet: return Polar.chalk
            case .selected: return Polar.select
            case .danger: return Polar.attention
            }
        }
    }
    static let pressedFillOpacity = 0.75

    var kind: Kind = .quiet
    var compact: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        PolarButtonFace(configuration: configuration, kind: kind, compact: compact)
    }
}

private struct PolarButtonFace: View {
    let configuration: ButtonStyle.Configuration
    let kind: PolarButtonStyle.Kind
    let compact: Bool
    @Environment(\.isEnabled) private var isEnabled

    private var outline: Color {
        switch kind {
        case .selected: return Polar.accent
        case .danger: return Polar.attention.opacity(0.45)
        case .prominent, .quiet: return Color.white.opacity(0.06)
        }
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: compact ? 8 : 10, style: .continuous)
        configuration.label
            .font(.polarUI(compact ? 12 : 13, weight: .semibold))
            .foregroundStyle(kind.legend)
            .padding(.horizontal, compact ? 10 : 14)
            .padding(.vertical, compact ? 5 : 8)
            .frame(minHeight: compact ? 26 : 32)
            .background(shape.fill(kind.fill.opacity(configuration.isPressed ? PolarButtonStyle.pressedFillOpacity : 1)))
            .overlay(shape.stroke(outline, lineWidth: 1))
            .shadow(color: kind == .prominent ? Polar.accent.opacity(0.35) : .clear, radius: 10)
            .opacity(isEnabled ? 1 : 0.4)
            // The key keeps its drawn size; the space around it is touchable.
            .frame(minWidth: PolarTouch.minimum, minHeight: PolarTouch.minimum)
            .contentShape(Rectangle())
    }
}

// MARK: Touch slider

#if os(iOS)
/// The travel of every fader and dial on iOS: the system slider, which only
/// moves when its thumb is dragged. A scroll that begins on the track scrolls
/// the page and leaves the light alone; the drawn faders used on the desktop
/// jump to wherever they are touched, so they are not used here.
struct PolarTouchSlider: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    var tint: Color = Polar.accent
    /// A colour ramp drawn above the travel, where position has a colour.
    var ramp: LinearGradient? = nil
    var quantize: (Double) -> Double = { $0 }
    var onEditingChanged: (Bool) -> Void = { _ in }

    var body: some View {
        VStack(spacing: 0) {
            if let ramp {
                Capsule().fill(ramp).frame(height: 4).accessibilityHidden(true)
            }
            Slider(value: Binding(get: { min(range.upperBound, max(range.lowerBound, value)) },
                                  set: { value = quantize($0) }),
                   in: range, onEditingChanged: onEditingChanged)
                .tint(tint)
                .frame(minHeight: PolarTouch.minimum)
        }
    }
}
#endif

// MARK: Instrument slider

/// A horizontal fader with a lit fill, a glowing cap and an SF Mono readout.
/// Dragging previews continuously; `onCommit` fires once on release so
/// callers can send a single confirmed command. Arrow keys and VoiceOver
/// adjust in `step` increments.
struct InstrumentSlider: View {
    let title: String
    @Binding var value: Double
    var range: ClosedRange<Double> = 0...1
    var step: Double = 0.01
    var fill: [Color] = [Polar.accent, Polar.mint]
    var readout: (Double) -> String = { "\(Int(($0 * 100).rounded()))%" }
    var onCommit: ((Double) -> Void)? = nil

    private var fraction: Double {
        let span = range.upperBound - range.lowerBound
        guard span > 0 else { return 0 }
        return min(max((value - range.lowerBound) / span, 0), 1)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                PolarSectionLabel(title)
                Spacer()
                Text(readout(value))
                    .font(.polarMono(12, weight: .semibold))
                    .foregroundStyle(Polar.chalk)
            }
            travel
        }
        .focusableCompat()
        .onHorizontalMoveCompat { nudge($0) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(readout(value))
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: nudge(1)
            case .decrement: nudge(-1)
            @unknown default: break
            }
        }
    }

    #if os(iOS)
    private var travel: some View {
        PolarTouchSlider(value: $value, range: range, tint: fill.last ?? Polar.accent, quantize: snapped,
                         onEditingChanged: { editing in if !editing { onCommit?(value) } })
    }
    #else
    @State private var dragging = false

    private var travel: some View {
        GeometryReader { proxy in
            let width = max(1, proxy.size.width)
            ZStack(alignment: .leading) {
                Capsule().fill(Polar.stage)
                    .overlay(Capsule().stroke(Polar.rule, lineWidth: 1))
                Capsule()
                    .fill(LinearGradient(colors: fill, startPoint: .leading, endPoint: .trailing))
                    .frame(width: max(10, width * fraction))
                    .shadow(color: (fill.last ?? Polar.accent).opacity(0.45), radius: 8)
                Circle()
                    .fill(Polar.chalk)
                    .frame(width: dragging ? 18 : 16, height: dragging ? 18 : 16)
                    .shadow(color: Color.black.opacity(0.4), radius: 2, y: 1)
                    .offset(x: min(max(0, width * fraction - 8), width - 16))
            }
            .frame(height: 10)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { drag in
                        dragging = true
                        value = quantized(Double(drag.location.x / width))
                    }
                    .onEnded { drag in
                        dragging = false
                        let final = quantized(Double(drag.location.x / width))
                        value = final
                        onCommit?(final)
                    }
            )
        }
        .frame(height: 22)
    }

    private func quantized(_ raw: Double) -> Double {
        let clamped = min(max(raw, 0), 1)
        return snapped(range.lowerBound + clamped * (range.upperBound - range.lowerBound))
    }
    #endif

    private func snapped(_ rawValue: Double) -> Double {
        guard step > 0 else { return rawValue }
        let stepped = (rawValue / step).rounded() * step
        return min(max(stepped, range.lowerBound), range.upperBound)
    }

    private func nudge(_ direction: Int) {
        let next = min(max(value + Double(direction) * step * 5, range.lowerBound), range.upperBound)
        value = next
        onCommit?(next)
    }
}

// MARK: Instrument dial

/// A 270° dial, used for white point. The arc is drawn in the quantity's own
/// gradient (warm → cool for Kelvin). On the desktop, drag it or use the arrow
/// keys; on iOS the dial is a read-out over a system slider, because dragging
/// up and down on it is also how the page scrolls.
struct InstrumentDial: View {
    let title: String
    @Binding var value: Double
    var range: ClosedRange<Double>
    var step: Double = 100
    var arc: [Color] = [Color(hex: 0xFFB765), Color(hex: 0xFFF3E0), Color(hex: 0x9FC2FF)]
    var readout: (Double) -> String = { "\(Int($0)) K" }
    var diameter: CGFloat = 132
    var onCommit: ((Double) -> Void)? = nil

    #if !os(iOS)
    @State private var dragStart: Double? = nil
    #endif

    private var fraction: Double {
        let span = range.upperBound - range.lowerBound
        guard span > 0 else { return 0 }
        return min(max((value - range.lowerBound) / span, 0), 1)
    }

    var body: some View {
        VStack(spacing: 10) {
            #if os(iOS)
            face
            PolarTouchSlider(value: $value, range: range, tint: .clear,
                             ramp: LinearGradient(colors: arc, startPoint: .leading, endPoint: .trailing),
                             quantize: quantized,
                             onEditingChanged: { editing in if !editing { onCommit?(value) } })
            #else
            face
                .contentShape(Circle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { drag in
                            let start = dragStart ?? value
                            if dragStart == nil { dragStart = value }
                            let span = range.upperBound - range.lowerBound
                            let delta = Double(-drag.translation.height + drag.translation.width) / 220 * span
                            value = quantized(start + delta)
                        }
                        .onEnded { _ in
                            dragStart = nil
                            onCommit?(value)
                        }
                )
            #endif
        }
        .focusableCompat()
        .onVerticalMoveCompat { nudge($0) }
        .onHorizontalMoveCompat { nudge($0) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(readout(value))
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: nudge(1)
            case .decrement: nudge(-1)
            @unknown default: break
            }
        }
    }

    private var face: some View {
        ZStack {
            Circle()
                .trim(from: 0, to: 0.75)
                .stroke(Polar.stage, style: StrokeStyle(lineWidth: 12, lineCap: .round))
                .rotationEffect(.degrees(135))
            Circle()
                .trim(from: 0, to: 0.75 * fraction)
                .stroke(AngularGradient(colors: arc, center: .center,
                                        startAngle: .degrees(0), endAngle: .degrees(270)),
                        style: StrokeStyle(lineWidth: 12, lineCap: .round))
                .rotationEffect(.degrees(135))
                .shadow(color: (arc.last ?? Polar.accent).opacity(0.35), radius: 8)
            Circle()
                .fill(RadialGradient(colors: [Polar.raisedHi, Polar.desk],
                                     center: .topLeading, startRadius: 4, endRadius: diameter * 0.5))
                .padding(22)
                .overlay(Circle().stroke(Color.white.opacity(0.06), lineWidth: 1).padding(22))
            VStack(spacing: 2) {
                Text(readout(value))
                    .font(.polarMono(17, weight: .semibold))
                    .foregroundStyle(Polar.chalk)
                Text(title)
                    .font(.polarUI(11, weight: .medium))
                    .foregroundStyle(Polar.meter)
            }
        }
        .frame(width: diameter, height: diameter)
    }

    private func quantized(_ raw: Double) -> Double {
        let stepped = step > 0 ? (raw / step).rounded() * step : raw
        return min(max(stepped, range.lowerBound), range.upperBound)
    }

    private func nudge(_ direction: Int) {
        let next = quantized(value + Double(direction) * step)
        value = next
        onCommit?(next)
    }
}

// MARK: Segment strip

/// A read-out of a zoned fixture: one cell per addressable unit, lit in the
/// unit's colour, numbered every `labelEvery` units (and always on the
/// selected unit) in SF Mono. Long strips wrap into rows of `rowLength` so
/// a 75-segment H612B stays scannable. Selection is optional: pass nil to
/// draw a display-only strip.
struct SegmentStrip: View {
    struct Cell: Equatable {
        var color: Color
        var isOn: Bool
    }

    enum Axis { case horizontal, columns }

    let cells: [Cell]
    var unitName: String = "segment"
    var axis: Axis = .horizontal
    var rowLength: Int? = nil
    var labelEvery: Int = 1
    var cellHeight: CGFloat = 34
    var selection: Binding<Set<Int>>? = nil

    private var rows: [[Int]] {
        let all = Array(cells.indices)
        guard let rowLength, rowLength > 0, all.count > rowLength else { return [all] }
        return stride(from: 0, to: all.count, by: rowLength).map {
            Array(all[$0..<min($0 + rowLength, all.count)])
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: axis == .columns ? 0 : 10) {
            ForEach(Array(rows.enumerated()), id: \.offset) { rowIndex, row in
                VStack(alignment: .leading, spacing: 4) {
                    if rows.count > 1, let first = row.first, let last = row.last {
                        Text("\(unitName.capitalized)s \(first + 1)–\(last + 1)")
                            .font(.polarMono(12))
                            .foregroundStyle(Polar.meter)
                    }
                    HStack(spacing: axis == .columns ? 4 : 3) {
                        ForEach(row, id: \.self) { index in
                            cell(index)
                        }
                    }
                }
                .id(rowIndex)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(cells.count) \(unitName)s")
    }

    private func isSelected(_ index: Int) -> Bool {
        selection?.wrappedValue.contains(index) ?? false
    }

    private func showsLabel(_ index: Int) -> Bool {
        labelEvery <= 1 || (index + 1) % labelEvery == 0 || index == 0 || isSelected(index)
    }

    @ViewBuilder
    private func cell(_ index: Int) -> some View {
        let item = cells[index]
        let selected = isSelected(index)
        let shape = RoundedRectangle(cornerRadius: axis == .columns ? 5 : 4, style: .continuous)
        let face = VStack(spacing: 3) {
            shape
                .fill(item.isOn
                      ? AnyShapeStyle(LinearGradient(colors: [item.color.mixed(with: .white, amount: 0.18),
                                                              item.color.opacity(0.78)],
                                                     startPoint: .top, endPoint: .bottom))
                      : AnyShapeStyle(Polar.raised))
                .overlay(shape.stroke(selected ? Polar.select : Color.white.opacity(0.07),
                                      lineWidth: selected ? 2 : 1))
                .shadow(color: item.isOn ? item.color.opacity(0.4) : .clear, radius: 5)
                .frame(height: cellHeight)
            Text(showsLabel(index) ? "\(index + 1)" : " ")
                .font(.polarMono(12, weight: selected ? .bold : .medium))
                .foregroundStyle(selected ? Polar.select : Polar.meter)
                .polarDrawingText()
        }
        .frame(minWidth: 10, maxWidth: .infinity)
        .help("\(unitName.capitalized) \(index + 1)\(item.isOn ? "" : " · off")")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(unitName.capitalized) \(index + 1)")
        .accessibilityValue(item.isOn ? (selected ? "On, selected" : "On") : "Off")

        if let selection {
            Button {
                if selection.wrappedValue.contains(index) {
                    selection.wrappedValue.remove(index)
                } else {
                    selection.wrappedValue.insert(index)
                }
            } label: { face.contentShape(Rectangle()) }
            .buttonStyle(.plain)
            .accessibilityAddTraits(selected ? .isSelected : [])
        } else {
            face
        }
    }
}

// MARK: Checkbox

/// The drawn tick, for rows that are themselves the button.
struct PolarCheckmark: View {
    let isOn: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 5, style: .continuous)
        shape
            .fill(isOn ? Polar.accentFill : Polar.raised)
            .overlay(shape.stroke(isOn ? Polar.accent : Polar.meter, lineWidth: 1))
            .overlay {
                if isOn {
                    Image(systemName: "checkmark")
                        .font(.system(size: 10, weight: .heavy))
                        .foregroundStyle(.white)
                }
            }
            .frame(width: 18, height: 18)
            .accessibilityHidden(true)
    }
}

/// A square Polar checkbox that works the same on macOS and iOS.
struct PolarCheckbox: View {
    @Binding var isOn: Bool
    let label: String

    var body: some View {
        Button {
            isOn.toggle()
        } label: {
            PolarCheckmark(isOn: isOn).lumenInteractiveTarget(minimumSize: PolarTouch.minimum)
        }
        .buttonStyle(PolarSwatchButtonStyle())
        .accessibilityLabel(label)
        .accessibilityValue(isOn ? "Included" : "Not included")
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

// MARK: Swatch button

/// Press feedback for colour chips without the system's disabled dimming,
/// which turns saturated swatches muddy on the dark stage.
struct PolarSwatchButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.92 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// A line of small swatches. On touch each one needs 44 points, so they wrap
/// instead of running off the screen.
struct SwatchFlow<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        #if os(iOS)
        LazyVGrid(columns: [GridItem(.adaptive(minimum: PolarTouch.minimum, maximum: 60), spacing: 4)],
                  alignment: .leading, spacing: 4, content: content)
        #else
        HStack(spacing: 6, content: content)
        #endif
    }
}

/// Lays its children out in a line and starts another when the width runs out.
struct PolarFlow: Layout {
    var spacing: CGFloat = 8
    var lineSpacing: CGFloat = 4

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        let lines = self.lines(in: width, sizes: sizes(of: subviews, in: width))
        return CGSize(width: lines.map(\.width).max() ?? 0,
                      height: lines.map(\.height).reduce(0, +) + lineSpacing * CGFloat(max(0, lines.count - 1)))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let sizes = self.sizes(of: subviews, in: bounds.width)
        var y = bounds.minY
        for line in self.lines(in: bounds.width, sizes: sizes) {
            var x = bounds.minX
            for index in line.items {
                let size = sizes[index]
                subviews[index].place(at: CGPoint(x: x, y: y + (line.height - size.height) / 2),
                                      proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += line.height + lineSpacing
        }
    }

    /// Each at its own size. One wider than the whole line takes the line and
    /// the height its text then needs, rather than being cut off.
    private func sizes(of subviews: Subviews, in width: CGFloat) -> [CGSize] {
        subviews.map { subview in
            let ideal = subview.sizeThatFits(.unspecified)
            guard ideal.width > width else { return ideal }
            return CGSize(width: width, height: subview.sizeThatFits(ProposedViewSize(width: width, height: nil)).height)
        }
    }

    struct Line: Equatable {
        var items: [Int] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    func lines(in width: CGFloat, sizes: [CGSize]) -> [Line] {
        var lines: [Line] = []
        var current = Line()
        for (index, size) in sizes.enumerated() {
            let needed = current.items.isEmpty ? size.width : current.width + spacing + size.width
            if !current.items.isEmpty, needed > width {
                lines.append(current)
                current = Line(items: [index], width: size.width, height: size.height)
            } else {
                current.items.append(index)
                current.width = needed
                current.height = max(current.height, size.height)
            }
        }
        if !current.items.isEmpty { lines.append(current) }
        return lines
    }
}

extension View {
    /// For a bar that stays on screen while the page moves under it. Its text
    /// stops growing at the largest ordinary size: at the accessibility sizes
    /// a full-size bar takes most of a phone and leaves no page to reach. The
    /// page itself keeps growing.
    func polarPinnedBar() -> some View {
        dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }

    /// For numbers written on a picture of a fixture. A strip is as wide as the
    /// screen whatever the text size, so bigger numbers only push each other
    /// out; the same numbers are on the painter's tiles at full size.
    func polarDrawingText() -> some View {
        lineLimit(1).minimumScaleFactor(0.7).dynamicTypeSize(...DynamicTypeSize.large)
    }
}

/// A row of tools: one line on the desktop, as many as it takes on touch.
struct PolarToolRow<Content: View>: View {
    var spacing: CGFloat = 8
    @ViewBuilder let content: () -> Content

    var body: some View {
        #if os(iOS)
        PolarFlow(spacing: spacing) { content() }
        #else
        HStack(spacing: spacing, content: content)
        #endif
    }
}

/// The exact numbers behind a painter's selection. The desktop keeps them in
/// their own short scroller. On touch that would trap the page's scroll, so
/// they fold away instead and the page stays the only thing that scrolls.
struct ExactValuesList<Rows: View>: View {
    let count: Int
    var minimumWidth: CGFloat? = nil
    @ViewBuilder let rows: () -> Rows

    var body: some View {
        #if os(iOS)
        DisclosureGroup("Exact values (\(count))") {
            LazyVStack(alignment: .leading, spacing: 0, content: rows)
        }
        #else
        ScrollView(minimumWidth == nil ? .vertical : [.horizontal, .vertical]) {
            VStack(spacing: 0, content: rows).frame(minWidth: minimumWidth)
        }
        .frame(height: min(260, CGFloat(count) * 54))
        #endif
    }
}

/// Covers the system colour well with a Polar swatch. The swatch ignores hits,
/// so clicks still reach the ColorPicker underneath and open the system panel.
extension View {
    func polarColorWell(_ color: Color, width: CGFloat = 34, height: CGFloat = 22) -> some View {
        self
            .labelsHidden()
            .frame(width: width, height: height)
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(color)
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.22), lineWidth: 1)
                    )
                    .allowsHitTesting(false)
            )
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
    }
}

// MARK: - Rooms and Looks

/// A miniature of the current room. Use the very same normalised anchors as
/// the canvas, including when a light is off or has not answered yet.
struct RoomLightThumbnail: View {
    let room: Room
    let lights: [LightDevice]
    @AppStorage(AppPreferenceKey.subduedLighting) private var subdued = false
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        GeometryReader { proxy in
            let frame = CGRect(origin: .zero, size: proxy.size).insetBy(dx: 5, dy: 5)
            ZStack {
                Polar.stage
                ForEach(lights) { light in
                    let anchor = room.anchor(for: light.id)
                    ThumbnailPoint(light: light, glow: !subdued && !reduceTransparency)
                        .position(x: frame.minX + frame.width * CGFloat(anchor.x),
                                  y: frame.minY + frame.height * CGFloat(anchor.y))
                }
                Rectangle().inset(by: 3).stroke(Polar.meter.opacity(0.42), lineWidth: 0.6)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .accessibilityHidden(true)
    }

    private struct ThumbnailPoint: View {
        @ObservedObject var light: LightDevice
        let glow: Bool

        var body: some View {
            let lit = light.isOn && !light.isStale
            Circle()
                .fill(lit ? light.color.mixed(with: .white, amount: 0.42) : Polar.wall)
                .frame(width: glow ? 3 : 4, height: glow ? 3 : 4)
                .background {
                    if lit && glow {
                        Circle().fill(RadialGradient(colors: [light.color.opacity(0.4 + light.brightness * 0.5),
                                                              light.color.opacity(0)],
                                                     center: .center, startRadius: 1, endRadius: 13))
                            .frame(width: 26, height: 26)
                    }
                }
        }
    }
}

/// A different landscape for each quick Look. The foreground picks up
/// its real palette. Saved Looks also work with a single color.
struct LookArtwork: View {
    let colors: [Color]
    var symbol: String?
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let sky = illustration
        let first = sky?.horizon ?? colors.first ?? Polar.raised
        let last = sky?.zenith ?? colors.last ?? first
        ZStack {
            LinearGradient(colors: [last, first, last.mixed(with: .black, amount: 0.45)],
                           startPoint: .top, endPoint: .bottom)
            GeometryReader { proxy in
                let w = proxy.size.width
                let h = proxy.size.height
                RadialGradient(colors: [first.mixed(with: .white, amount: 0.6), first.opacity(0)],
                               center: UnitPoint(x: 0.73, y: 0.12), startRadius: 0, endRadius: w * 0.68)
                if let sky {
                    Circle().fill(sky.sun)
                        .frame(width: h * sky.diameter, height: h * sky.diameter)
                        .shadow(color: sky.sun.opacity(0.65), radius: 8)
                        .position(x: w * 0.72, y: h * 0.32)
                }
                ForEach(0..<2, id: \.self) { layer in
                    contour(width: w, height: h, offset: CGFloat(layer) * 0.19)
                        .fill((layer == 0 ? (colors.dropFirst().first ?? last) : last)
                            .mixed(with: .black, amount: 0.71).opacity(0.48))
                }
            }
            LinearGradient(colors: [.clear, .black.opacity(0.08), .black.opacity(contrast == .increased ? 0.98 : 0.9)],
                           startPoint: .top, endPoint: .bottom)
        }
        .clipped()
        .accessibilityHidden(true)
    }

    private var illustration: (zenith: Color, horizon: Color, sun: Color, diameter: CGFloat)? {
        switch symbol {
        case "sunset.fill": return (Color(hex: 0xAB5066), Color(hex: 0xFFAB68), Color(hex: 0xFFE5A1), 0.31)
        case "book.closed.fill": return (Color(hex: 0xAC6A45), Color(hex: 0xFFD489), Color(hex: 0xFFFAD5), 0.40)
        case "film.fill": return (Color(hex: 0x292753), Color(hex: 0xA091D1), Color(hex: 0xFDF1D7), 0.17)
        case "sun.max.fill": return (Color(hex: 0x2977AA), Color(hex: 0x96DBF7), Color(hex: 0xFFF7D5), 0.27)
        default: return nil
        }
    }

    private func contour(width w: CGFloat, height h: CGFloat, offset d: CGFloat) -> Path {
        var path = Path()
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: w * x, y: h * (y + d)) }
        path.move(to: point(0, 1))
        switch symbol {
        case "book.closed.fill":
            path.addLine(to: point(0, 0.11))
            path.addQuadCurve(to: point(0.5, 0.53), control: point(0.26, 0.15))
            path.addQuadCurve(to: point(1, 0.11), control: point(0.74, 0.15))
        case "film.fill":
            for (x, y) in [(0.0, 0.55), (0.25, 0.34), (0.42, 0.55), (0.76, 0.22), (1.0, 0.51)] {
                path.addLine(to: point(x, y))
            }
        case "sun.max.fill":
            path.addLine(to: point(0, 0.48))
            path.addCurve(to: point(1, 0.52), control1: point(0.3, 0.15), control2: point(0.7, 0.9))
        default:
            path.addLine(to: point(0, 0.61))
            path.addCurve(to: point(1, 0.43), control1: point(0.36, 0.27), control2: point(0.55, 0.71))
        }
        path.addLine(to: point(1, 1))
        path.closeSubpath()
        return path
    }
}

// MARK: - Optional visual guide

enum RoomGuide: String, CaseIterable {
    case outline = "Outline"
    case bedroom = "Bedroom"
    case lounge = "Lounge"
    case studio = "Studio"

    /// Only the isolated sample room starts furnished. A saved local
    /// preference always takes precedence over the initial value.
    static func initial(for room: Room, demo: Bool) -> RoomGuide {
        demo && room.name == "Sample Room" ? .bedroom : .outline
    }

    static func key(for roomID: UUID) -> String { "LumenDesk.guide.\(roomID.uuidString)" }
}

/// The study's neutral floor and five monochrome lighting passes, rendered
/// offline. The five coordinates describe the drawing, never the user's
/// lights. Sample the room at each surface, then draw the direct light at
/// each actual anchor. Cost stays at six textures for any fixture count.
struct BedroomLighting {
    static let points: [CGPoint] = [
        CGPoint(x: 0.20, y: 0.20), CGPoint(x: 0.42, y: 0.12),
        CGPoint(x: 0.88, y: 0.20), CGPoint(x: 0.12, y: 0.62),
        CGPoint(x: 0.73, y: 0.87)
    ]

    struct Source {
        let position: CGPoint
        let color: Color
        let brightness: Double
    }

    static func weight(at point: CGPoint, from position: CGPoint, mirrored: Bool) -> Double {
        let x = Double(position.x - (mirrored ? 1 - point.x : point.x)) * 1.5
        let y = Double(position.y - point.y)
        return exp(-8.0 * (x * x + y * y))
    }

    static func tints(from sources: [Source], mirrored: Bool) -> [Color] {
        var sums = Array(repeating: SIMD3<Double>.zero, count: points.count)
        var weights = Array(repeating: 0.0, count: points.count)
        for source in sources where source.brightness > 0 {
            let rgb = source.color.rgbComponents
            // The study uses the same response curves for hue and level.
            // Clamp extended-gamut values before fractional powers.
            func channel(_ value: Double) -> Double { pow(min(1, max(0, value)), 1.55) }
            let radiance = SIMD3(channel(rgb.r), channel(rgb.g), channel(rgb.b))
                * pow(min(1, source.brightness), 0.72)
            for (i, point) in points.enumerated() {
                let w = weight(at: point, from: source.position, mirrored: mirrored)
                weights[i] += w
                sums[i] += radiance * w
            }
        }
        return sums.enumerated().map { i, sum in
            let tint = sum * (1.0 / max(0.82, weights[i]))
            return Color(red: tint.x, green: tint.y, blue: tint.z)
        }
    }
}

struct BedroomFloor: View {
    let tints: [Color]
    let mirrored: Bool
    let subdued: Bool

    var body: some View {
        ZStack {
            Polar.stage
            // The pass intensity is stored in the alpha channel. Tint the
            // mask explicitly so bitmap capture and on-screen compositing
            // both preserve the dark floor and independent light colors.
            Color(hex: 0x3A3D53)
                .mask(Image("BedroomPass0").resizable())
                .blendMode(.plusLighter)
            ForEach(tints.indices, id: \.self) { i in
                tints[i]
                    .mask(Image("BedroomPass\(i + 1)").resizable())
                    .opacity(subdued ? 0.28 : 0.96)
                    .blendMode(.plusLighter)
            }
        }
        .compositingGroup()
        .scaleEffect(x: mirrored ? -1 : 1, y: 1)
        .clipShape(RoundedRectangle(cornerRadius: Polar.radiusStage, style: .continuous))
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Scales only the drawing. A light keeps the same coordinates when this
/// layer is toggled, mirrored or removed.
struct RoomBlueprint: View {
    let guide: RoomGuide
    let mirrored: Bool

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            ZStack {
                floor(size).stroke(Polar.meter.opacity(0.52), lineWidth: 1.6)
                details(size).stroke(Polar.meter.opacity(0.34), lineWidth: 1)
            }
            .scaleEffect(x: mirrored && guide != .outline ? -1 : 1, y: 1)
        }
    }

    private func floor(_ size: CGSize) -> Path {
        let w = size.width
        let h = size.height
        var p = Path()
        p.move(to: CGPoint(x: 0.34 * w, y: h - 3))
        p.addLine(to: CGPoint(x: 3, y: h - 3))
        p.addLine(to: CGPoint(x: 3, y: 3))
        p.addLine(to: CGPoint(x: w - 3, y: 3))
        p.addLine(to: CGPoint(x: w - 3, y: h - 3))
        p.addLine(to: CGPoint(x: 0.34 * w + min(0.14 * w, 0.27 * h), y: h - 3))
        p.addRect(CGRect(x: 0.69 * w, y: 0, width: w * 0.19, height: 6))
        p.addRect(CGRect(x: 0, y: h * 0.35, width: 6, height: h * 0.28))
        return p
    }

    private func details(_ size: CGSize) -> Path {
        let w = size.width
        let h = size.height
        let hinge = CGPoint(x: w * 0.34, y: h - 3)
        let radius = min(0.14 * w, 0.27 * h)
        var p = Path()
        p.move(to: hinge)
        p.addArc(center: hinge, radius: radius, startAngle: .degrees(-90), endAngle: .zero, clockwise: false)
        func box(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat, _ corner: CGFloat = 6) {
            let rect = CGRect(x: w * x, y: h * y, width: w * width, height: h * height)
            p.addRoundedRect(in: rect, cornerSize: CGSize(width: corner, height: corner))
        }
        func workstation() {
            box(0.56, 0.81, 0.39, 0.16, 2)
            box(0.62, 0.87, 0.11, 0.05, 1)
            box(0.81, 0.84, 0.08, 0.09, 2)
            box(0.62, 0.72, 0.11, 0.1, 12)
        }
        switch guide {
        case .outline:
            return p
        case .bedroom:
            box(0.23, 0.05, 0.37, 0.61, 10)
            box(0.245, 0.09, 0.16, 0.13)
            box(0.425, 0.09, 0.16, 0.13)
            box(0.25, 0.26, 0.33, 0.37, 2)
            box(0.25, 0.27, 0.33, 0.03, 2)
            box(0.09, 0.05, 0.10, 0.16)
            box(0.64, 0.05, 0.10, 0.16)
            workstation()
        case .lounge:
            box(0.06, 0.48, 0.22, 0.44, 12)
            box(0.08, 0.56, 0.15, 0.28, 12)
            box(0.36, 0.44, 0.34, 0.19, 22)
            box(0.26, 0.05, 0.49, 0.23, 12)
            for i in 0..<3 { box(0.29 + CGFloat(i) * 0.145, 0.1, 0.14, 0.16) }
        case .studio:
            workstation()
            box(0.05, 0.06, 0.18, 0.58)
            box(0.25, 0.23, 0.1, 0.2, 12)
            box(0.09, 0.18, 0.025, 0.29, 1)
            box(0.16, 0.21, 0.04, 0.21, 1)
        }
        for i in 0..<5 { box(0.91, 0.32 + CGFloat(i) * 0.058, 0.07, 0.058, 1) }
        for i in 0..<6 {
            let center = CGPoint(x: w * 0.86, y: h * 0.135)
            let r = min(w, h) * 0.075
            let leaf = CGRect(x: -r * 0.42, y: -r, width: 0.84 * r, height: 2 * r)
            let transform = CGAffineTransform(translationX: center.x, y: center.y).rotated(by: CGFloat(i) * .pi / 6)
            p.addEllipse(in: leaf, transform: transform)
        }
        return p
    }
}
