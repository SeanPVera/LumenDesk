import SwiftUI

/// Hardware-aware color studio for Govee RGBIC devices. Strip-like fixtures
/// expose paintable segments; fixed fixtures such as H60B0 expose their named
/// physical lighting zones.
///
/// With Preview on, editing streams to the light over the razer LAN command.
/// That stream is volatile, so leaving without applying is a true cancel: the
/// light goes back and the draft is kept for next time. Apply either writes a
/// static device layout or holds the frame through streaming, depending on
/// the model. Nothing but Apply installs a layout.
struct GoveeSegmentEditorView: View {
    @EnvironmentObject var manager: LightManager
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject var device: LightDevice
    var embedded = false
    var embeddedWidth: CGFloat = 900
    var initialSelection: Set<Int> = []
    var initialDraft: GoveeSegmentState? = nil
    var onDraftChange: ((GoveeSegmentState?) -> Void)? = nil

    @State private var draft: GoveeSegmentState = GoveeSegmentState(colors: [])
    @State private var openingState: GoveeSegmentState? = nil
    @State private var selection: Set<Int> = []
    @State private var paintColor: Color = .white
    @State private var blendEndColor: Color = Color(hue: 0.62, saturation: 1, brightness: 1)
    @State private var livePreview: Bool = true
    @State private var confirmingUniformLayout = false
    @State private var savingPreset: Bool = false
    @State private var presetName: String = ""
    @State private var loaded: Bool = false
    @State private var dragTargetSelected: Bool? = nil
    /// Zones that are on, newest first. Fixtures that can only run some of
    /// their zones at once give up the one that has been lit longest, so the
    /// studio remembers the order the user switched them on.
    @State private var zoneActivationOrder: [Int] = []
    /// Explains the most recent automatic swap, until the next power change.
    @State private var zoneLimitNote: String? = nil

    private var profile: GoveeSegmentProfile { manager.segmentStudioProfile(for: device) ?? .generic }
    private var layout: GoveeSegmentLayout { profile.layout }
    private var isUplighter: Bool { layout == .lamp && profile.hasFixedSegmentCount }
    /// True when the fixture cannot light every zone at the same time.
    private var limitsZones: Bool { profile.limitsSimultaneousZones }
    private var zoneLimit: Int { profile.simultaneousZoneLimit ?? draft.segmentCount }
    private var isStringLights: Bool { layout == .stringLights }
    private var isCurtain: Bool { layout == .curtain }
    private var studioName: String {
        switch layout {
        case .lamp where isUplighter: return "Uplighter Color Studio"
        case .stringLights: return "String Light Studio"
        case .curtain: return "Curtain Column Studio"
        default: return "Segment Studio"
        }
    }
    private var unitName: String { profile.editorUnitName }

    /// Only explicitly selected regions receive paint and intensity edits.
    private var targetIndexes: [Int] {
        SpectrumRegionSelection.targets(selected: selection, available: Set(draft.colors.indices)).sorted()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            subtitle
            if embedded {
                editorContent(wide: embeddedWidth >= 820)
            } else {
                GeometryReader { geometry in
                    ScrollView { editorContent(wide: geometry.size.width >= 820) }
                }
            }
            footer
        }
        // Embedded in a Light Page panel: inset like the Luna and Shapes
        // painters (the panel's section label already supplies the top).
        .padding(.horizontal, embedded ? PolarSpacing.md : 20)
        .padding(.bottom, embedded ? PolarSpacing.md : 20)
        .padding(.top, embedded ? 0 : 20)
        .sheetFrame(minWidth: embedded ? nil : 620, idealWidth: embedded ? nil : 1000,
                    minHeight: embedded ? nil : 560, idealHeight: embedded ? nil : 740)
        .background(embedded ? AnyView(Color.clear) : AnyView(Polar.stage))
        .confirmationDialog("Replace the pattern on \(device.label)?",
                            isPresented: $confirmingUniformLayout, titleVisibility: .visible) {
            Button("Apply one colour", role: .destructive, action: applyToLight)
            Button("Keep editing", role: .cancel) {}
        } message: {
            Text("This applies one colour across the layout. Each zone keeps its draft brightness and power.")
        }
        .onAppear(perform: load)
        .onDisappear {
            // A workspace switch may already have replaced the device objects.
            guard loaded, manager.devices.contains(where: { $0 === device }) else { return }
            loaded = false
            manager.closeSegmentStudio(for: device, draft: draft)
            onDraftChange?(draft == openingState ? nil : draft)
        }
    }

    @ViewBuilder private func editorContent(wide: Bool) -> some View {
        if wide {
            HStack(alignment: .top, spacing: 28) {
                spatialTools.frame(maxWidth: .infinity)
                paintToolsColumn.frame(width: 310)
            }
        } else {
            VStack(alignment: .leading, spacing: 20) {
                spatialTools
                paintToolsColumn
            }
        }
    }

    private var spatialTools: some View {
        VStack(alignment: .leading, spacing: 16) {
            PolarSectionLabel("Controller \u{2192} \(unitName) order")
            stripSection
            if limitsZones { zonePowerSection }
            selectionToolbar
            DisclosureGroup("Exact values") { exactSegmentValues.padding(.top, 10) }
            DisclosureGroup("Hardware") { setupSection.padding(.top, 12) }
        }
    }

    private var paintToolsColumn: some View {
        VStack(alignment: .leading, spacing: 20) {
            PolarSectionLabel(selection.isEmpty ? "Select \(unitName)s to paint" : "Paint \(selection.count) selected",
                              color: selection.isEmpty ? Polar.meter : Polar.select)
            paintSection
            brightnessSection.disabled(targetIndexes.isEmpty)
            if profile.supportsGradient { gradientSection.disabled(targetIndexes.isEmpty) }
            DisclosureGroup("Presets") { presetSection.padding(.top, 12) }
        }
    }

    private var exactSegmentValues: some View {
        let indices = selection.sorted().filter { draft.colors.indices.contains($0) }
        return VStack(alignment: .leading, spacing: 8) {
            PolarSectionLabel("Selected \(unitName)s · \(indices.count)")
            if indices.isEmpty {
                Text("Select \(unitName)s to inspect their exact values.").font(.caption).foregroundStyle(Lumen.meter)
            } else {
                Text("RGB is the held color. Intensity is 1–100%; power applies separately.")
                    .font(.caption).foregroundStyle(Lumen.meter)
                ExactValuesList(count: indices.count) {
                    ForEach(indices, id: \.self) { index in
                        SpectrumValueRow(name: "\(unitName.capitalized) \(index + 1)", color: draft.colors[index].color,
                                         intensity: Binding(get: { draft.colors[index].brightness }, set: { value in
                            updateDraft { $0.colors[index].brightness = value }
                        }), intensityRange: 0.01...1, state: draft.colors[index].isOn ? "Draft" : "Off") { color in
                            updateDraft { state in
                                let old = state.colors[index]
                                state.colors[index] = GoveeSegmentColor(color: color, brightness: old.brightness, isOn: old.isOn)
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: - Header & captions

    private var header: some View {
        HStack {
            Label(embedded ? studioName : "\(studioName) — \(device.label)", systemImage: layout.icon)
                .font(.polarDisplay(embedded ? 16 : 19))
                .foregroundStyle(Polar.chalk)
            Spacer()
            if !embedded { Button("Close") { dismiss() }.keyboardShortcut(.cancelAction) }
        }
    }

    private var subtitleLine: String {
        let units = "\(draft.segmentCount) \(unitName)\(draft.segmentCount == 1 ? "" : "s")"
        let hardware = limitsZones ? "\(units), \(zoneLimit) lit at a time" : units
        return [layout.displayName, device.sku ?? "Model not reported", hardware].joined(separator: " · ")
    }

    @ViewBuilder
    private var subtitle: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(subtitleLine)
                .font(.polarMono(12))
                .foregroundStyle(Polar.meter)
            if !profile.usesUplighterSections {
                Label(livePreview && device.isOn
                      ? "Live preview · Apply to keep the layout"
                      : "Draft · Apply to change the light",
                      systemImage: livePreview && device.isOn ? "eye" : "pencil")
                    .font(.polarUI(13, weight: .medium))
                    .foregroundStyle(Polar.select)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !profile.recognized {
                Label("This model isn't in the segment catalog. Set the segment count below to match what the Govee Home app shows; non-RGBIC devices ignore segment commands.",
                      systemImage: "questionmark.circle")
                    .font(.caption)
                    .foregroundStyle(Lumen.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if manager.isDemoMode {
                Label("Demo mode: the layout is saved and simulated, no packets are sent.", systemImage: "play.rectangle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - Strip

    private var stripSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            stripView
            Text(selectionCaption)
                .font(.caption2)
                .foregroundStyle(Lumen.meter)
        }
    }

    private var selectionCaption: String {
        if selection.isEmpty {
            return "Select numbered \(unitName)s to edit, or choose All to paint the whole light. None leaves every region untouched."
        }
        return "\(selection.count) \(unitName)\(selection.count == 1 ? "" : "s") selected — colors and brightness apply to the selection."
    }

    @ViewBuilder
    private var stripView: some View {
        if isUplighter {
            uplighterZoneView
        } else if isStringLights {
            stringLightView
        } else if isCurtain, columnsFit {
            curtainColumnView
        } else {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: max(38, PolarTouch.minimum)), spacing: 4)], spacing: 4) {
                ForEach(0..<max(1, draft.segmentCount), id: \.self) { index in
                    segmentCell(index: index, width: 0)
                }
            }
            .overlay {
                GeometryReader { proxy in
                    Color.clear
                        .contentShape(Rectangle())
                        .simultaneousGesture(
                            dragSelectGesture(
                                width: max(1, proxy.size.width),
                                count: max(1, draft.segmentCount)
                            )
                        )
                        .allowsHitTesting(false)
                }
            }
            .accessibilityLabel("Segment order from controller, \(draft.segmentCount) segments")
        }
    }

    /// The width a row of numbered units has. Unknown outside a light page.
    private var stripWidth: CGFloat? {
        guard embedded else { return nil }
        let inner = embeddedWidth - PolarSpacing.md * 2
        return embeddedWidth >= 820 ? inner - 338 : inner
    }

    /// How many units fit on one line at a touchable size. No limit on the
    /// desktop, where a pointer can hit a narrow column.
    private var unitsPerLine: Int? {
        guard PolarTouch.minimum > 0, let stripWidth else { return nil }
        return max(1, Int((stripWidth + 4) / (PolarTouch.minimum + 4)))
    }

    /// A curtain is drawn as one line of columns only while each can be
    /// touched; narrower than that, its columns wrap like any other strip.
    private var columnsFit: Bool { unitsPerLine.map { $0 >= draft.segmentCount } ?? true }

    private var stringLightRows: [[Int]] {
        let style = profile.stringLightStyle?.unitsPerEditorRow ?? 15
        let rowCapacity = min(style, unitsPerLine ?? style)
        return stride(from: 0, to: draft.segmentCount, by: rowCapacity).enumerated().map { row, start in
            let indexes = Array(start..<min(start + rowCapacity, draft.segmentCount))
            return row.isMultiple(of: 2) ? indexes : Array(indexes.reversed())
        }
    }

    private var stringLightView: some View {
        VStack(alignment: .leading, spacing: 12) {
                ForEach(Array(stringLightRows.enumerated()), id: \.offset) { row, indexes in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(row.isMultiple(of: 2) ? "Order \u{2192}" : "\u{2190} Order")
                            .font(.polarMono(11)).foregroundStyle(Polar.meter)
                        HStack(spacing: 4) {
                            ForEach(indexes, id: \.self) { index in
                                segmentCell(index: index, width: 0)
                            }
                        }
                    }
                }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("String light with \(draft.segmentCount) \(unitName)s in alternating rows")
    }

    /// Every column fits the width: no sideways scrolling, whatever the count.
    private var curtainColumnView: some View {
        HStack(alignment: .top, spacing: 4) {
            ForEach(0..<draft.segmentCount, id: \.self) { index in
                let isSelected = selection.contains(index)
                Button { toggleSelection(index) } label: {
                    VStack(spacing: 6) {
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(LinearGradient(colors: [color(at: index).mixed(with: .white, amount: 0.18),
                                                          color(at: index)],
                                                 startPoint: .top, endPoint: .bottom))
                            .frame(height: 96)
                            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .stroke(Color.white.opacity(0.10), lineWidth: 1))
                        Text("\(index + 1)")
                            .font(.polarMono(11, weight: isSelected ? .bold : .medium))
                            .foregroundStyle(isSelected ? Polar.select : Polar.meter)
                        Circle()
                            .fill(isSelected ? Polar.select : Color.clear)
                            .overlay(Circle().stroke(isSelected ? Polar.select : Polar.rule, lineWidth: 1.5))
                            .frame(width: 9, height: 9)
                    }
                    .padding(4)
                    .frame(maxWidth: .infinity)
                    .background(RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(isSelected ? Polar.select.opacity(0.12) : Color.clear))
                    .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .stroke(isSelected ? Polar.select : Color.clear, lineWidth: 1.5)
                        .allowsHitTesting(false))
                    .contentShape(RoundedRectangle(cornerRadius: 9))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Curtain column \(index + 1)")
                .accessibilityValue(isSelected ? "Selected" : "Not selected")
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Curtain with \(draft.segmentCount) editable columns")
    }

    private var uplighterZoneView: some View {
        VStack(spacing: 8) {
            ForEach(0..<min(profile.zoneNames.count, draft.segmentCount), id: \.self) { index in
                uplighterZoneRow(index)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Uplighter lighting zones")
    }

    /// One zone card: tapping it selects the zone for painting, the inline
    /// color picker and brightness slider edit that zone directly, and the
    /// switch on the trailing edge decides whether the lamp lights it at all.
    private func uplighterZoneRow(_ index: Int) -> some View {
        let isSelected = selection.contains(index)
        let isLit = zoneIsOn(index)
        let zoneBrightness = draft.colors.indices.contains(index) ? draft.colors[index].brightness : 1.0
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Button {
                    toggleSelection(index)
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: uplighterZoneIcon(index))
                            .font(.polarUI(18, weight: .semibold))
                            .foregroundStyle(isLit ? heldColor(at: index) : Color.secondary)
                            .frame(width: 32, height: 32)
                            .background(heldColor(at: index).opacity(isLit ? 0.16 : 0.05), in: Circle())
                        VStack(alignment: .leading, spacing: 2) {
                            Text(profile.zoneNames[index])
                                .font(.callout.weight(.semibold))
                                .foregroundStyle(isLit ? Color.primary : Color.secondary)
                            Text(uplighterZoneDetail(index))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        uplighterZoneSwatch(index)
                        Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                            .accessibilityHidden(true)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(profile.zoneNames[index]), \(isSelected ? "selected" : "not selected"), \(isLit ? "on" : "off")")
                .accessibilityAddTraits(isSelected ? .isSelected : [])

                ColorPicker("", selection: Binding(
                    get: { heldColor(at: index) },
                    set: { newColor in
                        if !selection.contains(index) { selection.insert(index) }
                        paintColor = newColor
                        updateDraft { state in
                            guard state.colors.indices.contains(index) else { return }
                            let existing = state.colors[index]
                            state.colors[index] = GoveeSegmentColor(
                                color: newColor,
                                brightness: existing.brightness,
                                isOn: existing.isOn
                            )
                        }
                    }
                ), supportsOpacity: false)
                .labelsHidden()
                .accessibilityLabel("\(profile.zoneNames[index]) color")

                Toggle("", isOn: zonePowerBinding(index))
                    .toggleStyle(.switch)
                    .labelsHidden()
                    .tint(Polar.mint)
                    .accessibilityLabel("\(profile.zoneNames[index]) power")
            }

            HStack(spacing: 8) {
                Text("Intensity")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Slider(
                    value: Binding(
                        get: { zoneBrightness },
                        set: { newValue in
                            if !selection.contains(index) { selection.insert(index) }
                            updateDraft { state in
                                guard state.colors.indices.contains(index) else { return }
                                state.colors[index].brightness = newValue
                            }
                        }
                    ),
                    in: 0.05...1.0
                )
                .controlSize(.small)
                .accessibilityLabel("\(profile.zoneNames[index]) brightness")
                Text("\(Int((zoneBrightness * 100).rounded()))%")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(width: 36, alignment: .trailing)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, minHeight: 58, alignment: .leading)
        .background(heldColor(at: index).opacity(isLit ? 0.08 : 0.02), in: RoundedRectangle(cornerRadius: 6))
        .overlay {
            RoundedRectangle(cornerRadius: 6)
                .stroke(isSelected ? Color.accentColor : Lumen.hairline,
                        lineWidth: isSelected ? 2 : 0.5)
                .allowsHitTesting(false)
        }
    }

    /// A lit zone shows its color; a switched-off one shows the color it is
    /// holding, dimmed, so the user can still see what will come back.
    private func uplighterZoneSwatch(_ index: Int) -> some View {
        let isLit = zoneIsOn(index)
        return RoundedRectangle(cornerRadius: 5)
            .fill(isLit ? color(at: index) : heldColor(at: index).opacity(0.14))
            .frame(width: 72, height: 30)
            .overlay {
                if !isLit {
                    Text("Off")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
            }
            .overlay {
                RoundedRectangle(cornerRadius: 5)
                    .stroke(selection.contains(index) ? Color.accentColor : Lumen.hairlineStrong,
                            lineWidth: selection.contains(index) ? 2 : 0.5)
            }
            .accessibilityHidden(true)
    }

    // MARK: - Zone power (fixtures that can't light every zone at once)

    private var zonePowerSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("\(draft.poweredCount) of \(draft.segmentCount) \(unitName)s on",
                  systemImage: draft.isFullyDark ? "power" : "power.circle.fill")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            Text(zoneLimitExplanation)
                .font(.caption2)
                .foregroundStyle(Lumen.meter)
                .fixedSize(horizontal: false, vertical: true)
            if !profile.zoneCombinations.isEmpty {
                HStack(spacing: 6) {
                    ForEach(Array(profile.zoneCombinations.enumerated()), id: \.offset) { _, zones in
                        zoneCombinationChip(zones)
                    }
                    Spacer(minLength: 0)
                }
                HStack(spacing: 6) {
                    ForEach(0..<min(profile.zoneNames.count, draft.segmentCount), id: \.self) { zone in
                        zoneCombinationChip([zone], label: "\(profile.zoneShortName(zone)) only")
                    }
                    Spacer(minLength: 0)
                }
            }
            if let zoneLimitNote {
                Label(zoneLimitNote, systemImage: "arrow.triangle.swap")
                    .font(.caption2)
                    .foregroundStyle(Lumen.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if draft.isFullyDark {
                Label("Every \(unitName) is switched off — applying this leaves the lamp dark.",
                      systemImage: "moon.zzz")
                    .font(.caption2)
                    .foregroundStyle(Lumen.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Lumen.surfaceRaised, in: RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Lumen.hairline, lineWidth: 0.5)
            .allowsHitTesting(false))
        .accessibilityElement(children: .contain)
    }

    private var zoneLimitExplanation: String {
        "This lamp lights \(zoneLimit) of its \(draft.segmentCount) \(unitName)s at once. Switching on another turns off whichever has been lit longest."
    }

    /// "Ripple", "Ripple and Side ring", "A, B and C".
    private func zoneNameList(_ zones: [Int]) -> String {
        let names = zones.map { profile.zoneName($0) }
        guard let last = names.last else { return "no \(unitName)s" }
        guard names.count > 1 else { return last }
        return names.dropLast().joined(separator: ", ") + " and " + last
    }

    private func zoneCombinationChip(_ zones: [Int], label: String? = nil) -> some View {
        let isCurrent = draft.poweredSegments == zones
        let names = zoneNameList(zones)
        let title = label ?? zones.map { profile.zoneShortName($0) }.joined(separator: " + ")
        return Button {
            applyZoneCombination(zones)
        } label: {
            Text(title)
                .font(.caption.weight(isCurrent ? .semibold : .regular))
                .frame(minHeight: 44)
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(isCurrent ? Color.accentColor.opacity(0.22) : Lumen.surfaceLoud, in: Capsule())
                .overlay(Capsule().stroke(isCurrent ? Color.accentColor : Lumen.hairline,
                                          lineWidth: isCurrent ? 1.5 : 0.5)
                    .allowsHitTesting(false))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help("Light \(names)")
        .accessibilityLabel("Light \(names)")
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
    }

    private func uplighterZoneDetail(_ index: Int) -> String {
        switch index {
        case 0: return "Ripple wall-washing light"
        case 1: return "Room ambience"
        default: return "Focused daily illumination"
        }
    }

    private func uplighterZoneIcon(_ index: Int) -> String {
        switch index {
        case 0: return "water.waves"
        case 1: return "circle.dotted.circle.fill"
        default: return "lightbulb.fill"
        }
    }

    @ViewBuilder
    private func segmentCell(index: Int, width: CGFloat) -> some View {
        let isSelected = selection.contains(index)
        Button { toggleSelection(index) } label: {
            VStack(spacing: 4) {
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(cellFill(index))
                    .frame(height: 22)
                Text("\(index + 1)")
                    .font(.polarMono(10, weight: isSelected ? .bold : .medium))
                    .foregroundStyle(isSelected ? Polar.select : Polar.meter)
            }
            .padding(3)
            .frame(maxWidth: .infinity, minHeight: 44)
            .overlay(alignment: .topTrailing) {
                if isSelected {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.polarUI(12, weight: .bold))
                        .foregroundStyle(Polar.stage, Polar.chalk)
                        .background(Polar.chalk, in: Circle())
                        .padding(4)
                        .accessibilityHidden(true)
                }
            }
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(isSelected ? Polar.select.opacity(0.12) : Polar.raised.opacity(0.6)))
            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous)
                .stroke(isSelected ? Polar.select : Polar.ruleSoft, lineWidth: isSelected ? 1.5 : 1)
                .allowsHitTesting(false))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(unitName.capitalized) \(index + 1)")
        .accessibilityValue(isSelected ? "Selected" : "Not selected")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func color(at index: Int) -> Color {
        guard draft.colors.indices.contains(index) else { return .white }
        return draft.colors[index].litColor
    }

    /// The color a segment is holding, whether or not it is currently lit.
    private func heldColor(at index: Int) -> Color {
        guard draft.colors.indices.contains(index) else { return .white }
        return draft.colors[index].color
    }

    private func zoneIsOn(_ index: Int) -> Bool {
        draft.colors.indices.contains(index) ? draft.colors[index].isOn : true
    }

    /// COB cells preview gradient blending by easing each cell's edges toward
    /// its neighbors, approximating what the diffuser does.
    private func cellFill(_ index: Int) -> LinearGradient {
        let current = draft.colors.indices.contains(index) ? draft.colors[index] : GoveeSegmentColor(hex: 0xFFFFFF)
        guard draft.gradient, draft.segmentCount > 1 else {
            return LinearGradient(colors: [current.litColor, current.litColor], startPoint: .leading, endPoint: .trailing)
        }
        let previous = draft.colors.indices.contains(index - 1) ? draft.colors[index - 1] : current
        let next = draft.colors.indices.contains(index + 1) ? draft.colors[index + 1] : current
        return LinearGradient(colors: [GoveeSegmentColor.interpolate(previous, current, fraction: 0.5).litColor,
                                       current.litColor,
                                       GoveeSegmentColor.interpolate(current, next, fraction: 0.5).litColor],
                              startPoint: .leading, endPoint: .trailing)
    }

    /// One gesture covers both tap-to-toggle and sweep-to-select: the first
    /// touched segment decides whether the sweep selects or deselects.
    private func dragSelectGesture(width: CGFloat, count: Int) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                let stride = width / CGFloat(count)
                guard stride > 0 else { return }
                let index = min(count - 1, max(0, Int(value.location.x / stride)))
                if dragTargetSelected == nil {
                    dragTargetSelected = !selection.contains(index)
                }
                if dragTargetSelected == true { selection.insert(index) } else { selection.remove(index) }
            }
            .onEnded { _ in dragTargetSelected = nil }
    }

    private func toggleSelection(_ index: Int) {
        if selection.contains(index) { selection.remove(index) } else { selection.insert(index) }
    }

    // MARK: - Selection tools

    private var selectionToolbar: some View {
        PolarToolRow {
            if limitsZones {
                // Next to the per-zone power switches, these need to read as
                // painting selection rather than as more on/off controls.
                Text("Select")
                    .font(.caption2)
                    .foregroundStyle(Lumen.meter)
            }
            Group {
                Button("All") { selection = Set(0..<draft.segmentCount) }
                Button("None") { selection = [] }
                Button("Invert") { selection = Set((0..<draft.segmentCount).filter { !selection.contains($0) }) }
                if !isUplighter {
                    Button("Every Other") { selection = Set(stride(from: 0, to: draft.segmentCount, by: 2)) }
                }
            }
            .buttonStyle(PolarButtonStyle(kind: .quiet, compact: true))
            #if os(macOS)
            Spacer()
            #endif
            if !isUplighter {
                Button {
                    rotate(by: 1)
                } label: {
                    Image(systemName: "arrow.left")
                }
                .buttonStyle(PolarButtonStyle(kind: .quiet, compact: true))
                .help("Shift all colors one segment left")
                .accessibilityLabel("Shift colors left")
                Button {
                    rotate(by: -1)
                } label: {
                    Image(systemName: "arrow.right")
                }
                .buttonStyle(PolarButtonStyle(kind: .quiet, compact: true))
                .help("Shift all colors one segment right")
                .accessibilityLabel("Shift colors right")
            }
        }
        .controlSize(.small)
    }

    // MARK: - Paint tools

    private var paintSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: max(34, PolarTouch.minimum)), spacing: 8)], spacing: 8) {
                ForEach(FixtureColorSwatches.values, id: \.label) { swatch in
                    paintSwatch(swatch.color, help: swatch.label, label: "Paint \(swatch.label)")
                }
                ForEach(manager.recentColors) { recent in
                    paintSwatch(recent.color, help: "\(recent.name) · \(recent.hex)",
                                label: "Paint recent color \(recent.name)")
                }
                ColorPicker("", selection: $paintColor, supportsOpacity: false)
                    .polarColorWell(paintColor, width: max(30, PolarTouch.minimum), height: max(30, PolarTouch.minimum))
                    .onChange(of: paintColor) { newValue in paintTargets(with: newValue) }
                    .accessibilityLabel("Paint color")
                    .disabled(targetIndexes.isEmpty)
            }
            if targetIndexes.isEmpty {
                Text("Pick \(unitName)s first, or press All.")
                    .font(.polarUI(12))
                    .foregroundStyle(Polar.meter)
            }
            if let whites = profile.segmentWhiteRange {
                whitePointRow(whites)
            }
            PolarToolRow(spacing: 10) {
                Button("Blend across selection", action: blendAcrossSelection)
                    .buttonStyle(PolarButtonStyle(kind: .quiet, compact: true))
                    .disabled(targetIndexes.count < 2)
                    .help("Fades from the paint color to the end color across the selected \(unitName)s")
                ColorPicker("", selection: $blendEndColor, supportsOpacity: false)
                    .polarColorWell(blendEndColor, width: max(34, PolarTouch.minimum), height: max(22, PolarTouch.minimum))
                    .accessibilityLabel("Blend end color")
                Text("\u{2192} end color").font(.polarUI(12)).foregroundStyle(Polar.meter)
                #if os(macOS)
                Spacer(minLength: 0)
                #endif
            }
            if paintingOnlyDarkZones {
                Label("Everything you're painting is switched off, so the light won't change until you switch a \(unitName) on.",
                      systemImage: "moon.zzz")
                    .font(.polarUI(11))
                    .foregroundStyle(Polar.pending)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// Per-pod white point (H608x pods). The pods are RGB only, so
    /// each white is mixed from RGB and streamed like any colour; the
    /// segment remembers its Kelvin so the page and Looks can show it.
    private func whitePointRow(_ range: ClosedRange<Int>) -> some View {
        let steps = GoveeSegmentEditorView.whitePoints(in: range)
        return VStack(alignment: .leading, spacing: 6) {
            PolarSectionLabel("White point per \(unitName)")
            HStack(spacing: 6) {
                ForEach(steps, id: \.self) { kelvin in
                    let white = GoveeSegmentColor.white(kelvin: kelvin)
                    Button {
                        paintTargets(white: kelvin)
                    } label: {
                        VStack(spacing: 3) {
                            Circle()
                                .fill(white.color)
                                .overlay(Circle().stroke(Color.white.opacity(0.22), lineWidth: 1))
                                .frame(width: 22, height: 22)
                            Text(verbatim: "\(kelvin)")
                                .font(.polarMono(9))
                                .foregroundStyle(Polar.meter)
                        }
                        .frame(width: max(38, PolarTouch.minimum))
                        .frame(minHeight: PolarTouch.minimum)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(PolarSwatchButtonStyle())
                    .help("\(kelvin) K on the selected \(unitName)s")
                    .accessibilityLabel("White \(kelvin) kelvin")
                }
            }
        }
    }

    /// Five evenly spaced whites across the fixture's range, on 100 K steps.
    static func whitePoints(in range: ClosedRange<Int>) -> [Int] {
        let lower = range.lowerBound, upper = range.upperBound
        guard upper > lower else { return [lower] }
        return (0..<5).map { step in
            let raw = Double(lower) + Double(upper - lower) * Double(step) / 4
            return Int((raw / 100).rounded()) * 100
        }
    }

    /// A vivid paint chip. It never dims: with nothing selected a tap is a
    /// no-op and the caption under the palette says what to do.
    private func paintSwatch(_ color: Color, help: String, label: String) -> some View {
        Button {
            paintColor = color
            paintTargets(with: color)
        } label: {
            Circle()
                .fill(color)
                .overlay(Circle().stroke(Color.white.opacity(0.22), lineWidth: 1))
                .overlay(Circle().stroke(paintColor == color ? Polar.select : Color.clear, lineWidth: 2).padding(-4))
                .frame(width: 26, height: 26)
                .frame(width: max(34, PolarTouch.minimum), height: max(34, PolarTouch.minimum))
                .contentShape(Circle())
        }
        .buttonStyle(PolarSwatchButtonStyle())
        .help(help)
        .accessibilityLabel(label)
    }

    /// True when every segment a paint action would touch is switched off —
    /// the edit is stored, but nothing about it shows on the light.
    private var paintingOnlyDarkZones: Bool {
        let targets = targetIndexes.filter { draft.colors.indices.contains($0) }
        guard !targets.isEmpty else { return false }
        return targets.allSatisfy { !draft.colors[$0].isOn }
    }

    private var brightnessSection: some View {
        LumenFader(
            label: "Selected \(unitName)s",
            value: selectionBrightness,
            range: 0.05...1,
            track: .tint(paintColor),
            onEditingChanged: { editing in
                if !editing { manager.storeSegmentDraft(draft, for: device) }
            }
        )
        .accessibilityLabel("Brightness for selected \(unitName)s")
    }

    private var gradientSection: some View {
        Toggle(isOn: gradientBinding) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Blend colors between segments")
                Text("Melts neighboring segment colors into each other, like the Govee app's gradient switch.")
                    .font(.caption2)
                    .foregroundStyle(Lumen.meter)
            }
        }
        .toggleStyle(LumenRockerStyle())
    }

    // MARK: - Presets

    private var presetSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Presets").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Spacer()
                Button(savingPreset ? "Cancel" : "Save Current…") {
                    savingPreset.toggle()
                    presetName = ""
                }
                .buttonStyle(PolarButtonStyle(kind: .quiet, compact: true))
            }
            if savingPreset {
                HStack {
                    TextField("Preset name", text: $presetName)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit(savePreset)
                    Button("Save", action: savePreset)
                        .buttonStyle(PolarButtonStyle(kind: .prominent, compact: true))
                        .disabled(presetName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(manager.goveeSegmentPresets) { preset in
                        presetChip(preset, custom: true)
                    }
                    ForEach(GoveeSegmentPreset.recommended(for: profile)) { preset in
                        presetChip(preset, custom: false)
                    }
                }
                .padding(.vertical, 2)
            }
        }
    }

    private func presetChip(_ preset: GoveeSegmentPreset, custom: Bool) -> some View {
        Button {
            applyPreset(preset)
        } label: {
            VStack(spacing: 4) {
                SegmentMiniStripView(colors: preset.colors(for: 12).map(\.color))
                    .frame(width: 76, height: 14)
                HStack(spacing: 3) {
                    if custom {
                        Image(systemName: "person.fill")
                            .font(.polarUI(9))
                            .foregroundStyle(Lumen.meter)
                            .accessibilityHidden(true)
                    }
                    Text(preset.name).font(.caption2).lineLimit(1)
                }
            }
            .padding(7)
            .background(Lumen.surfaceRaised, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Lumen.hairline, lineWidth: 0.5)
                .allowsHitTesting(false))
            .contentShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .help(custom ? "\(preset.name) (saved preset)" : preset.name)
        .accessibilityLabel("Apply preset \(preset.name)")
        .contextMenu {
            if custom {
                Button("Delete Preset", role: .destructive) { manager.deleteSegmentPreset(preset.id) }
            }
        }
    }

    // MARK: - Setup (segment count, live preview)

    private var setupSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            if profile.hasFixedSegmentCount {
                Label(fixedTopologyTitle, systemImage: layout.icon)
                    .font(.callout.weight(.medium))
                Text(fixedTopologyDetail)
                    .font(.caption2)
                    .foregroundStyle(Lumen.meter)
            } else {
                HStack {
                    Stepper("\(unitName.capitalized)s: \(draft.segmentCount)",
                            value: segmentCountBinding,
                            in: 2...profile.maximumEditorSegmentCount)
                        .frame(maxWidth: 220)
                    if let detected = manager.segmentProfile(for: device),
                       draft.segmentCount != detected.defaultSegmentCount {
                        Button("Reset to \(detected.defaultSegmentCount)") {
                            segmentCountBinding.wrappedValue = detected.defaultSegmentCount
                        }
                        .buttonStyle(PolarButtonStyle(kind: .quiet, compact: true))
                    }
                    Spacer()
                }
                Text("Match the \(unitName) count the Govee Home app shows for this light.")
                    .font(.caption2)
                    .foregroundStyle(Lumen.meter)
            }
        }
    }

    private var fixedTopologyTitle: String {
        switch layout {
        case .lamp where limitsZones:
            return "\(profile.defaultSegmentCount) fixed lighting zones, \(zoneLimit) lit at a time"
        case .lamp: return "Three fixed hardware lighting zones"
        case .stringLights: return "\(profile.defaultSegmentCount) individually addressable \(unitName)s"
        case .curtain: return "\(profile.defaultSegmentCount) LAN-addressable curtain columns"
        default: return "Fixed \(profile.defaultSegmentCount)-\(unitName) hardware topology"
        }
    }

    private var fixedTopologyDetail: String {
        switch layout {
        case .lamp where limitsZones:
            return "\(zoneNameList(Array(0..<profile.zoneNames.count))) match the fixture's physical lamps, and it powers \(zoneLimit) of them at a time."
        case .lamp:
            return "Ripple, Side ring and Down light match the physical H60B0 lamps."
        case .stringLights:
            return "Each numbered \(unitName) maps to its physical position along the strand, starting at the controller."
        case .curtain:
            return "Each control maps to one vertical strand group. Per-bead curtain artwork remains in Govee Home."
        default:
            return "The editor count follows this fixture's physical hardware and cannot be resized."
        }
    }

    // MARK: - Footer

    private var footer: some View {
        VStack(alignment: .leading, spacing: 12) {
            Divider()
            if !profile.usesUplighterSections {
                Toggle("Preview on the light as I edit", isOn: $livePreview)
                    .toggleStyle(LumenRockerStyle())
                    .disabled(manager.isDemoMode || !device.isOn)
                    .onChange(of: livePreview) { enabled in
                        if enabled, hasDraft {
                            manager.previewSegments(device, state: draft)
                        } else if !enabled {
                            manager.endSegmentPreview(device)
                        }
                    }
            }
            LightDraftBar(
                hasDraft: hasDraft,
                canApply: hasDraft || manager.activeSegmentState(for: device.id) == nil,
                applyTitle: "Apply to light",
                note: applyNote,
                apply: requestApply,
                discard: discardDraft
            )
        }
    }

    private var hasDraft: Bool {
        guard let openingState else { return false }
        return !draft.paintsSameLayout(as: openingState)
    }

    private var applyNote: String {
        if profile.usesUplighterSections {
            return "Apply writes each zone with the lamp\u{2019}s own section command (ripple, side ring, down light). There\u{2019}s no live preview for this lamp, and the down light takes white only."
        }
        var note = profile.appliesViaStream
            ? "This light can\u{2019}t store a layout itself, so after Apply LumenDesk holds it on the light while the app is running."
            : "Apply writes the layout to the light, where it survives a power cycle."
        if !device.isOn, !manager.isDemoMode {
            note += " The light is off: nothing is previewed on it, and Apply turns it on."
        }
        return note
    }

    // MARK: - Bindings

    private var selectionBrightness: Binding<Double> {
        Binding(
            get: {
                let targets = targetIndexes.filter { draft.colors.indices.contains($0) }
                guard !targets.isEmpty else { return 1 }
                return targets.map { draft.colors[$0].brightness }.reduce(0, +) / Double(targets.count)
            },
            set: { newValue in
                guard !targetIndexes.isEmpty else { return }
                updateDraft(persist: false) { state in
                    for index in targetIndexes where state.colors.indices.contains(index) {
                        state.colors[index].brightness = newValue
                    }
                }
            }
        )
    }

    private func zonePowerBinding(_ index: Int) -> Binding<Bool> {
        Binding(get: { zoneIsOn(index) },
                set: { newValue in setZonePower(newValue, at: index) })
    }

    private var gradientBinding: Binding<Bool> {
        Binding(get: { draft.gradient },
                set: { newValue in updateDraft { $0.gradient = newValue } })
    }

    private var segmentCountBinding: Binding<Int> {
        Binding(get: { draft.segmentCount },
                set: { newValue in
                    updateDraft { $0.resize(to: max(2, min(profile.maximumEditorSegmentCount, newValue))) }
                    selection = Set(selection.filter { $0 < draft.segmentCount })
                })
    }

    // MARK: - Actions

    private func load() {
        guard !loaded else { return }
        loaded = true
        var state = manager.segmentState(for: device)
        if profile.hasFixedSegmentCount {
            state.resize(to: profile.defaultSegmentCount)
        } else if state.segmentCount < 2 {
            state.resize(to: profile.defaultSegmentCount)
        }
        // A layout saved before LumenDesk knew the fixture's zone limit — or
        // one grown by a resize — can light more zones than the lamp runs at
        // once. Open on something it can actually show, and say what changed.
        let requested = state.poweredSegments
        state = profile.enforcingZoneLimit(state)
        openingState = state
        draft = (initialDraft ?? manager.segmentDraft(for: device))
            .map { profile.enforcingZoneLimit(profile.normalizedEditorState($0)) } ?? state
        let trimmed = requested.filter { !state.colors[$0].isOn }
        zoneLimitNote = trimmed.isEmpty
            ? nil
            : "\(zoneNameList(trimmed)) switched off — this lamp lights \(zoneLimit) \(unitName)s at a time. Pick the ones you want."
        zoneActivationOrder = draft.poweredSegments.reversed()
        selection = SpectrumRegionSelection.targets(selected: initialSelection, available: Set(draft.colors.indices))
        paintColor = device.color
    }

    /// Switches one zone on or off. On fixtures with a zone limit, switching
    /// one on hands its slot over from the zone that has been lit longest,
    /// and the studio says which one it took.
    private func setZonePower(_ on: Bool, at index: Int) {
        guard draft.colors.indices.contains(index) else { return }
        var order = zoneActivationOrder.filter { $0 != index }
        if on { order.insert(index, at: 0) }
        var next = draft
        next.setPower(on, at: index)
        let limited = profile.enforcingZoneLimit(next, keeping: order)
        let displaced = next.poweredSegments.filter { !limited.colors[$0].isOn }
        zoneActivationOrder = order.filter { limited.colors[$0].isOn }
        zoneLimitNote = displaced.isEmpty
            ? nil
            : "\(zoneNameList(displaced)) switched off — this lamp lights \(zoneLimit) \(unitName)s at a time."
        updateDraft { $0 = limited }
        if on {
            selection.subtract(displaced)
            selection.insert(index)
        } else {
            selection.remove(index)
        }
    }

    /// Lights exactly one of the fixture's allowed zone combinations.
    private func applyZoneCombination(_ zones: [Int]) {
        zoneActivationOrder = zones.reversed()
        zoneLimitNote = nil
        updateDraft { $0.setPoweredSegments(zones) }
        selection = Set(zones.filter { draft.colors.indices.contains($0) })
    }

    /// Central mutation point: every edit optionally persists the draft and
    /// streams a live frame to the light.
    private func updateDraft(persist: Bool = true, _ mutate: (inout GoveeSegmentState) -> Void) {
        guard loaded, manager.animatingEffect(for: device.id) == nil else { return }
        mutate(&draft)
        if livePreview { manager.previewSegments(device, state: draft) }
        if persist { manager.storeSegmentDraft(draft, for: device) }
    }

    /// Painting changes the color a segment holds, never whether the fixture
    /// is lighting it — a switched-off zone keeps the new color for when it
    /// comes back on.
    private func paintTargets(with color: Color) {
        guard !targetIndexes.isEmpty else { return }
        updateDraft { state in
            for index in targetIndexes where state.colors.indices.contains(index) {
                let existing = state.colors[index]
                state.colors[index] = GoveeSegmentColor(color: color,
                                                        brightness: existing.brightness,
                                                        isOn: existing.isOn)
            }
        }
    }

    private func paintTargets(white kelvin: Int) {
        guard !targetIndexes.isEmpty else { return }
        updateDraft { state in
            for index in targetIndexes where state.colors.indices.contains(index) {
                let existing = state.colors[index]
                state.colors[index] = .white(kelvin: kelvin, brightness: existing.brightness, isOn: existing.isOn)
            }
        }
    }

    private func blendAcrossSelection() {
        let targets = targetIndexes
        guard targets.count >= 2 else { return }
        let start = GoveeSegmentColor(color: paintColor)
        let end = GoveeSegmentColor(color: blendEndColor)
        updateDraft { state in
            for (offset, index) in targets.enumerated() where state.colors.indices.contains(index) {
                let fraction = Double(offset) / Double(targets.count - 1)
                let blended = GoveeSegmentColor.interpolate(start, end, fraction: fraction)
                state.colors[index] = GoveeSegmentColor(red: blended.red, green: blended.green, blue: blended.blue,
                                                        brightness: state.colors[index].brightness,
                                                        isOn: state.colors[index].isOn)
            }
        }
    }

    private func rotate(by offset: Int) {
        updateDraft { state in
            let n = state.colors.count
            guard n > 1 else { return }
            let shift = ((offset % n) + n) % n
            state.colors = Array(state.colors[shift...] + state.colors[..<shift])
        }
    }

    /// Presets repaint the fixture without disturbing which zones it is
    /// running, unless the preset explicitly targets an Uplighter zone combination.
    private func applyPreset(_ preset: GoveeSegmentPreset) {
        updateDraft { state in
            let powered = (limitsZones ? preset.poweredZones : nil) ?? state.poweredSegments
            state.colors = preset.colors(for: state.segmentCount)
            state.setPoweredSegments(powered)
        }
        if limitsZones, let presetZones = preset.poweredZones {
            zoneActivationOrder = presetZones.reversed()
            zoneLimitNote = nil
        }
    }

    private func savePreset() {
        let trimmed = presetName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        manager.addSegmentPreset(name: trimmed, stops: draft.colors)
        savingPreset = false
        presetName = ""
    }

    private func discardDraft() {
        guard let openingState else { return }
        // Not a preview of the old layout: the overlay comes down, so the
        // light goes back to exactly what it was showing.
        draft = openingState
        manager.closeSegmentStudio(for: device, draft: openingState)
        selection = []
        zoneActivationOrder = openingState.poweredSegments.reversed()
        zoneLimitNote = nil
    }

    /// A uniform draft can still have individual zone powers and levels.
    /// Only compare the held colours, including those of unlit zones.
    static func hasPattern(_ state: GoveeSegmentState) -> Bool {
        guard let first = state.colors.first else { return false }
        return state.colors.dropFirst().contains { color in
            color.rgb255 != first.rgb255 || color.kelvin != first.kelvin
        }
    }

    private func requestApply() {
        let current = manager.activeSegmentState(for: device.id) ?? openingState
        if let current, Self.hasPattern(current), !Self.hasPattern(draft) {
            confirmingUniformLayout = true
        } else {
            applyToLight()
        }
    }

    private func applyToLight() {
        manager.applySegmentDraft(draft, to: device)
        openingState = draft
    }
}

// MARK: - Mini strip preview

/// Compact horizontal swatch bar used on light rows and preset chips.
struct SegmentMiniStripView: View {
    let colors: [Color]

    private var sampled: [Color] {
        guard colors.count > 16 else { return colors }
        return (0..<16).map { colors[$0 * colors.count / 16] }
    }

    var body: some View {
        HStack(spacing: 1) {
            ForEach(Array(sampled.enumerated()), id: \.offset) { _, color in
                Rectangle().fill(color)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 3))
        .overlay(RoundedRectangle(cornerRadius: 3).stroke(Lumen.hairlineStrong, lineWidth: 0.5))
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
