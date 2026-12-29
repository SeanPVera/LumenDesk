import SwiftUI

// MARK: - Light page
//
// Every fixture opens its own page from the Room Stage. The page shares one
// header (breadcrumb, previous / next light in the room, name, model line,
// status, power, brightness, Identify) and then shows the controls that fit
// that exact model: a hero read-out of the fixture and its painter.
//
// Painting reuses the studios that already speak each protocol (Govee
// segment stream, LIFX matrix, Nanoleaf Shapes), so a page never invents a
// command. Where a model's LAN interface stops short of a designed control
// (curtain beads), the page says what it really paints instead.

struct LightPageView: View {
    @EnvironmentObject private var manager: LightManager
    @ObservedObject var device: LightDevice
    /// Off where the system's own Back button is showing, on a compact window.
    var showsBackButton: Bool = true
    /// Opens another light's page (previous / next in the same room).
    var navigate: (String) -> Void = { _ in }
    /// Opens Add lights, for a controller that has to be paired again.
    var openSetup: (() -> Void)? = nil
    /// Returns to the Room Stage.
    var close: () -> Void = {}

    private var model: LightPageModel { LightPageModel.resolve(device) }
    private var room: Room? { manager.room(forLightID: device.id) }

    private var roomNeighbours: (previous: LightDevice?, next: LightDevice?) {
        guard let room else { return (nil, nil) }
        let lights = manager.devices(in: room)
        guard let index = lights.firstIndex(where: { $0.id == device.id }), lights.count > 1 else {
            return (nil, nil)
        }
        let previous = lights[(index - 1 + lights.count) % lights.count]
        let next = lights[(index + 1) % lights.count]
        return (previous, next)
    }

    var body: some View {
        GeometryReader { geometry in
            ScrollView {
                VStack(alignment: .leading, spacing: PolarSpacing.md) {
                    navigationBar
                    LightPageHeader(device: device, model: model, openSetup: openSetup)
                    content(width: geometry.size.width - PolarSpacing.page * 2)
                }
                .padding(PolarSpacing.page)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .background(Polar.stage)
        .foregroundStyle(Polar.chalk)
        .navigationTitle(device.label)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .onExitCommandCompat(perform: close)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(device.label) light page")
    }

    // MARK: Navigation

    private var navigationBar: some View {
        ViewThatFits(in: .horizontal) {
            navigationRow(named: true)
            navigationRow(named: false)
            navigationRow(named: false).labelStyle(.iconOnly)
        }
    }

    /// Leaving, and stepping to the next light. Both only navigate: a draft is
    /// kept as a draft, and nothing is sent.
    private func navigationRow(named: Bool) -> some View {
        HStack(spacing: PolarSpacing.xs) {
            if showsBackButton {
                Button(action: close) {
                    Label(room?.name ?? "Room", systemImage: "chevron.left")
                        .font(.polarUI(13, weight: .semibold))
                        .foregroundStyle(Polar.accent)
                        .lumenInteractiveTarget(minimumSize: PolarTouch.minimum)
                }
                .buttonStyle(.plain)
                .keyboardShortcut("[", modifiers: .command)
                .desktopHelp("Back to the Room Stage (⌘[ or Esc)")
                .accessibilityLabel("Back to \(room?.name ?? "the room")")
                if named {
                    Text("/").foregroundStyle(Polar.meter)
                    Text(device.label)
                        .font(.polarUI(13, weight: .semibold))
                        .lineLimit(1)
                }
            }
            Spacer(minLength: PolarSpacing.sm)
            if let previous = roomNeighbours.previous {
                Button { navigate(previous.id) } label: {
                    if named {
                        Text("Prev · \(previous.label)").lineLimit(1)
                    } else {
                        Label("Previous", systemImage: "chevron.up")
                    }
                }
                .buttonStyle(PolarButtonStyle(kind: .quiet, compact: true))
                .keyboardShortcut(.upArrow, modifiers: [.command, .option])
                .accessibilityLabel("Previous light, \(previous.label)")
            }
            if let next = roomNeighbours.next, next.id != roomNeighbours.previous?.id {
                Button { navigate(next.id) } label: {
                    if named {
                        Text("Next · \(next.label)").lineLimit(1)
                    } else {
                        Label("Next", systemImage: "chevron.down")
                    }
                }
                .buttonStyle(PolarButtonStyle(kind: .quiet, compact: true))
                .keyboardShortcut(.downArrow, modifiers: [.command, .option])
                .accessibilityLabel("Next light, \(next.label)")
            }
        }
    }

    // MARK: Model-specific content

    @ViewBuilder
    private func content(width: CGFloat) -> some View {
        switch model {
        case .lifxLuna, .fallback(.lunaMatrix):
            painterPanel {
                LIFXLunaEditorView(device: device, embedded: true, embeddedWidth: width)
            }
        case .lifxColorBulb(let variant):
            ColorBulbControls(device: device, variant: variant)
        case .fallback(.basic):
            ColorBulbControls(device: device, variant: nil)
        case .nanoleafEssentials:
            ColorBulbControls(device: device, variant: nil)
        case .nanoleafHexagons, .fallback(.nanoleafStudio):
            painterPanel {
                NanoleafShapesStudio(device: device, shapes: manager.shapes,
                                     presentation: .inline, wide: width >= 900)
            }
        case .goveeUplighter:
            GoveeHeroPanel(device: device, model: model)
            painterPanel {
                UplighterSectionsPanel(device: device, width: width)
            }
        case .goveeCurtain, .goveeCurtainString, .goveeCOBStrip, .goveeGlideBars,
             .goveeStringPods, .goveeStripS, .fallback(.goveeSegments):
            GoveeHeroPanel(device: device, model: model)
            painterPanel {
                GoveeSegmentEditorView(device: device, embedded: true, embeddedWidth: width)
            }
        }
    }

    private func painterPanel<Inner: View>(@ViewBuilder _ inner: () -> Inner) -> some View {
        VStack(alignment: .leading, spacing: PolarSpacing.sm) {
            PolarSectionLabel(model.painterTitle)
                .padding(.horizontal, PolarSpacing.md)
                .padding(.top, PolarSpacing.md)
            inner()
        }
        .polarPanel(padding: 0)
    }
}

// MARK: - Header

/// Name, model line, status, power, brightness and Identify. Identical on
/// every light page so the same muscle memory works on every fixture.
struct LightPageHeader: View {
    @EnvironmentObject private var manager: LightManager
    @ObservedObject var device: LightDevice
    let model: LightPageModel
    var openSetup: (() -> Void)? = nil

    private var status: RoomCanvasStatus { RoomCanvasStatus.resolve([device], manager: manager) }

    private var modelLine: String {
        if !model.modelLine.isEmpty { return model.modelLine }
        return [device.brand.displayName, device.sku].compactMap { $0 }.joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: PolarSpacing.md) {
            HStack(alignment: .top, spacing: PolarSpacing.md) {
                GlowingOrb(color: device.color, level: device.brightness, isOn: device.isOn,
                           silhouette: model.silhouette, size: 40, stale: device.isStale)
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: PolarSpacing.sm) {
                        identity(wraps: false)
                        Spacer(minLength: PolarSpacing.sm)
                        RoomCanvasStatusBadge(status: status)
                    }
                    VStack(alignment: .leading, spacing: PolarSpacing.xs) {
                        identity(wraps: true)
                        RoomCanvasStatusBadge(status: status, compact: true)
                    }
                }
            }

            ViewThatFits(in: .horizontal) {
                HStack(spacing: PolarSpacing.sm) { powerButtons; brightness.frame(minWidth: 220); identify }
                VStack(alignment: .leading, spacing: PolarSpacing.sm) {
                    HStack(spacing: PolarSpacing.sm) { powerButtons; identify }
                    brightness
                }
                VStack(alignment: .leading, spacing: PolarSpacing.sm) {
                    powerButtons
                    brightness
                    identify
                }
            }

            NeedsAttentionStrip(lights: [device], openSetup: openSetup)

            ExternalChangeNotice(deviceIDs: [device.id])
        }
        .polarPanel(padding: PolarSpacing.lg)
    }

    private func identity(wraps: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(device.label)
                .font(.polarDisplay(21, weight: .bold))
                .lineLimit(wraps ? nil : 1)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            Text(modelLine)
                .font(.polarUI(13))
                .foregroundStyle(Polar.meter)
                .lineLimit(wraps ? nil : 1)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var powerButtons: some View {
        PolarToolRow(spacing: PolarSpacing.xs) {
            Button { manager.setPower(device, on: true) } label: { Text("On").frame(minWidth: 40) }
                .buttonStyle(PolarButtonStyle(kind: device.isOn ? .prominent : .quiet))
                .accessibilityLabel("Turn on \(device.label)")
                .accessibilityAddTraits(device.isOn ? .isSelected : [])
            Button { manager.setPower(device, on: false) } label: { Text("Off").frame(minWidth: 40) }
                .buttonStyle(PolarButtonStyle(kind: device.isOn ? .quiet : .selected))
                .accessibilityLabel("Turn off \(device.label)")
                .accessibilityAddTraits(device.isOn ? [] : .isSelected)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Power")
    }

    private var brightness: some View {
        InstrumentSlider(
            title: "Brightness",
            value: Binding(
                get: { device.brightness },
                set: { manager.adjustBrightness(device, value: $0) }
            ),
            range: 0.01...1,
            onCommit: { manager.commitBrightness(device, value: $0) }
        )
    }

    private var identify: some View {
        Button { manager.identify(device) } label: {
            Label("Identify", systemImage: "lightbulb.max")
        }
        .buttonStyle(PolarButtonStyle(kind: .quiet))
        .desktopHelp("Flash this light so you can find it (Lights ▸ Identify Selected, ⌘I)")
    }
}

// MARK: - Colour bulb page

/// LIFX Mini, A19 and Color 800: one emitter, so the page is a big orb, a
/// white-point dial, colour swatches and a colour well. All wired to the
/// existing LIFX commands.
struct ColorBulbControls: View {
    @EnvironmentObject private var manager: LightManager
    @ObservedObject var device: LightDevice
    let variant: LIFXBulbVariant?
    @State private var kelvin: Double = 3500

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: PolarSpacing.md) {
                hero.frame(minWidth: 320)
                controls.frame(minWidth: 360)
            }
            VStack(spacing: PolarSpacing.md) {
                controls
                if let variant { variantChips(current: variant) }
            }
        }
        .onAppear { kelvin = Double(device.kelvin) }
        .onReceive(device.$kelvin) { kelvin = Double($0) }
    }

    private var hero: some View {
        VStack(spacing: PolarSpacing.lg) {
            PolarSectionLabel(LightPageModel.lifxColorBulb(.colorA19).heroTitle)
                .frame(maxWidth: .infinity, alignment: .leading)
            GlowingOrb(color: device.color, level: device.brightness, isOn: device.isOn,
                       silhouette: .bulb, size: 96, stale: device.isStale)
                .frame(height: 200)
            if let variant {
                variantChips(current: variant)
            }
        }
        .polarPanel(padding: PolarSpacing.lg)
    }

    private func variantChips(current: LIFXBulbVariant) -> some View {
        VStack(alignment: .leading, spacing: PolarSpacing.xs) {
            Text("Template for Mini · A19 · Color 800")
                .font(.polarUI(12))
                .foregroundStyle(Polar.meter)
            PolarFlow(spacing: 6) {
                ForEach(LIFXBulbVariant.allCases, id: \.rawValue) { item in
                    Text(item.chipLabel)
                        .font(.polarMono(12, weight: item == current ? .bold : .medium))
                        .foregroundStyle(item == current ? Polar.select : Polar.meter)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(item == current ? Polar.accent.opacity(0.2) : Polar.raised, in: Capsule())
                        .accessibilityLabel("\(item.displayName)\(item == current ? ", this light" : "")")
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: PolarSpacing.lg) {
            PolarSectionLabel(LightPageModel.lifxColorBulb(.colorA19).painterTitle)
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .center, spacing: PolarSpacing.xl) { whitePoint; colours }
                VStack(alignment: .leading, spacing: PolarSpacing.lg) { whitePoint.frame(maxWidth: .infinity); colours }
            }
            Text(rangeNote)
                .font(.polarUI(12))
                .foregroundStyle(Polar.meter)
                .fixedSize(horizontal: false, vertical: true)
        }
        .polarPanel(padding: PolarSpacing.lg)
    }

    /// The range this model really has, not the widest one any light has.
    private var rangeNote: String {
        let range = device.temperatureRange
        guard range.lowerBound < range.upperBound else {
            return "This model has one fixed white, \(LightTemperature.label(range.lowerBound))."
        }
        #if os(iOS)
        return "This light\u{2019}s whites run \(LightTemperature.label(range))."
        #else
        return "This light\u{2019}s whites run \(LightTemperature.label(range)). Drag the dial or use the arrow keys."
        #endif
    }

    @ViewBuilder
    private var whitePoint: some View {
        if device.temperatureRange.lowerBound < device.temperatureRange.upperBound {
            InstrumentDial(
                title: "White point",
                value: $kelvin,
                range: device.kelvinRange,
                onCommit: { manager.setKelvin(device, kelvin: Int($0)) }
            )
        }
    }

    private var colours: some View {
        VStack(alignment: .leading, spacing: PolarSpacing.sm) {
            Text("Colour")
                .font(.polarUI(12, weight: .semibold))
                .foregroundStyle(Polar.meter)
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(max(34, PolarTouch.minimum)), spacing: 8), count: 4),
                      alignment: .leading, spacing: 8) {
                ForEach(FixtureColorSwatches.values, id: \.label) { swatch in
                    Button { manager.setColor(device, color: swatch.color) } label: {
                        Circle()
                            .fill(swatch.color)
                            .frame(width: 30, height: 30)
                            .shadow(color: swatch.color.opacity(0.6), radius: 6)
                            .overlay(Circle().stroke(Color.white.opacity(0.2), lineWidth: 1))
                            .lumenInteractiveTarget(minimumSize: PolarTouch.minimum)
                    }
                    .buttonStyle(.plain)
                    .help(swatch.label)
                    .accessibilityLabel(swatch.label)
                }
            }
            HStack(spacing: 8) {
                ColorPicker("Custom colour", selection: Binding(
                    get: { device.color },
                    set: { manager.setColor(device, color: $0) }
                ), supportsOpacity: false)
                .polarColorWell(device.color, width: max(30, PolarTouch.minimum), height: max(30, PolarTouch.minimum))
                .accessibilityLabel("Custom colour")
                Text("Custom").font(.polarUI(12, weight: .semibold)).foregroundStyle(Polar.meter)
            }
        }
        .fixedSize(horizontal: true, vertical: false)
    }
}
