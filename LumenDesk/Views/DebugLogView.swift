import SwiftUI
#if os(macOS)
import AppKit
import UniformTypeIdentifiers
#else
import UIKit
#endif

/// Settings › Debug log: what LumenDesk did and what went wrong this
/// session, with filters, Copy, Export and Clear.
///
/// It observes the log itself, not `LightManager`, so new lines re-render
/// this page only. Export uses the save panel on macOS and the share sheet
/// on iOS rather than `fileExporter`: Settings already hangs one on an
/// ancestor for backups, and SwiftUI does not reliably present two of the
/// same file modifier in one hierarchy.
struct DebugLogSettingsPage: View {
    @EnvironmentObject private var manager: LightManager
    @ObservedObject var log: DebugLog
    @AppStorage(DebugLog.verbosePreferenceKey) private var verbose = false
    @State private var filter = DebugLogFilter()
    @State private var confirmingClear = false
    @State private var status: String?

    /// Rows drawn at once. The log holds more; Copy and Export carry it all.
    static let displayLimit = 300

    var body: some View {
        let all = log.entries
        let matching = filter.apply(to: all)
        let shown = Array(matching.suffix(Self.displayLimit).reversed())

        return VStack(alignment: .leading, spacing: PolarSpacing.sm) {
            controlsCard(all)
            filterCard(matching: matching.count, total: all.count, shown: shown.count)
            if shown.isEmpty {
                emptyState(hasEntries: !all.isEmpty)
            } else {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(shown.enumerated()), id: \.element.id) { index, entry in
                        if index > 0 { Rectangle().fill(Polar.ruleSoft).frame(height: 1) }
                        row(entry)
                    }
                }
                .padding(.vertical, 4)
                .background(RoundedRectangle(cornerRadius: Polar.radiusCard, style: .continuous).fill(Polar.desk))
                .overlay(RoundedRectangle(cornerRadius: Polar.radiusCard, style: .continuous)
                    .stroke(Polar.ruleSoft, lineWidth: 1))
            }
        }
        .onAppear { log.isVerbose = verbose }
        .onChange(of: verbose) { isOn in
            log.isVerbose = isOn
            log.record(.info, .app, isOn ? "Detailed logging turned on" : "Detailed logging turned off")
        }
        .confirmationDialog("Clear the debug log?", isPresented: $confirmingClear, titleVisibility: .visible) {
            Button("Clear Log", role: .destructive) {
                log.clear()
                log.record(.info, .app, "Debug log cleared")
                status = nil
            }
        } message: {
            Text("Every line recorded so far this session is removed. Export first if you need it.")
        }
    }

    // MARK: Cards

    private func controlsCard(_ entries: [DebugLogEntry]) -> some View {
        let errors = entries.filter { $0.level == .error }.count
        let warnings = entries.filter { $0.level == .warning }.count
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Record detailed traffic")
                Spacer()
                Toggle("Record detailed traffic", isOn: $verbose)
                    .toggleStyle(.switch)
                    .labelsHidden()
                    .tint(Polar.accent)
            }
            footnote("Adds every discovery reply, queued command and background poll failure. Leave it off unless you\u{2019}re chasing a problem.")
            PolarToolRow(spacing: 10) {
                Button("Copy All") { copy() }
                    .buttonStyle(PolarButtonStyle(kind: .quiet, compact: true))
                    .disabled(entries.isEmpty)
                Button("Export\u{2026}") { export() }
                    .buttonStyle(PolarButtonStyle(kind: .prominent, compact: true))
                    .disabled(entries.isEmpty)
                Spacer()
                Button("Clear\u{2026}") { confirmingClear = true }
                    .buttonStyle(PolarButtonStyle(kind: .danger, compact: true))
                    .disabled(entries.isEmpty)
            }
            HStack(spacing: 6) {
                Text("\(entries.count) line\(entries.count == 1 ? "" : "s")")
                if errors > 0 {
                    Text("\u{00B7} \(errors) error\(errors == 1 ? "" : "s")").foregroundStyle(Polar.attention)
                }
                if warnings > 0 {
                    Text("\u{00B7} \(warnings) warning\(warnings == 1 ? "" : "s")").foregroundStyle(Polar.pending)
                }
                Spacer()
                if let status {
                    Label(status, systemImage: "checkmark.circle")
                        .font(.polarUI(11, weight: .semibold))
                        .foregroundStyle(Polar.mint)
                        .lineLimit(1)
                }
            }
            .font(.polarMono(11))
            .foregroundStyle(Polar.meter)
            footnote("Kept in memory for this session only, newest \(log.capacity.formatted()) lines. Lines name your lights, their IDs and local network addresses, so read an export before you share it.")
        }
        .polarPanel(fill: Polar.desk, radius: Polar.radiusCard, padding: 14)
    }

    private func filterCard(matching: Int, total: Int, shown: Int) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Picker("Show", selection: $filter.minimumLevel) {
                    ForEach(DebugLogEntry.Level.allCases) { level in
                        Text(Self.filterTitle(for: level)).tag(level)
                    }
                }
                .fixedSize()
                Picker("Area", selection: $filter.category) {
                    Text("All areas").tag(DebugLogEntry.Category?.none)
                    ForEach(DebugLogEntry.Category.allCases) { category in
                        Text(category.title).tag(Optional(category))
                    }
                }
                .fixedSize()
                Spacer(minLength: 0)
            }
            TextField("Search the log", text: $filter.searchText)
                .textFieldStyle(.roundedBorder)
                .autocorrectionDisabled()
            if matching != total || matching > shown {
                footnote(matching > shown
                         ? "Showing the newest \(shown) of \(matching) matching lines. Copy or Export carries all \(total)."
                         : "\(matching) of \(total) lines match.")
            }
        }
        .polarPanel(fill: Polar.desk, radius: Polar.radiusCard, padding: 14)
    }

    private func emptyState(hasEntries: Bool) -> some View {
        VStack(spacing: 6) {
            Image(systemName: hasEntries ? "line.3.horizontal.decrease.circle" : "ladybug")
                .font(.system(size: 22, weight: .light))
                .foregroundStyle(Polar.meter)
            Text(hasEntries ? "No lines match these filters" : "Nothing logged yet")
                .font(.polarUI(13, weight: .semibold))
            Text(hasEntries
                 ? "Widen the level or area, or clear the search."
                 : "Scans, commands, errors and outside changes appear here as they happen.")
                .font(.polarUI(11))
                .foregroundStyle(Polar.meter)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(24)
        .polarPanel(fill: Polar.desk, radius: Polar.radiusCard, padding: 0)
    }

    private func row(_ entry: DebugLogEntry) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(Self.timeFormatter.string(from: entry.date))
                .font(.polarMono(10))
                .foregroundStyle(Polar.meter)
            Text(entry.level.title.uppercased())
                .font(.polarMono(9, weight: .bold))
                .foregroundStyle(Self.color(for: entry.level))
                .frame(width: 54, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.message)
                    .font(.polarMono(11))
                    .foregroundStyle(entry.level == .debug ? Polar.meter : Polar.chalk)
                    .fixedSize(horizontal: false, vertical: true)
                Text(entry.category.title)
                    .font(.polarUI(10))
                    .foregroundStyle(Polar.meter)
            }
            Spacer(minLength: 0)
        }
        .textSelection(.enabled)
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .accessibilityElement(children: .combine)
    }

    private func footnote(_ text: String) -> some View {
        Text(text)
            .font(.polarUI(11))
            .foregroundStyle(Polar.meter)
            .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: Actions

    private func exportText() -> String {
        log.exportText(header: manager.debugLogHeader())
    }

    private func copy() {
        let text = exportText()
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #else
        UIPasteboard.general.string = text
        #endif
        let count = log.entries.count
        status = "Copied \(count) line\(count == 1 ? "" : "s")"
    }

    private func export() {
        let name = Self.exportFileName(at: Date()) + ".txt"
        let text = exportText()
        status = nil
        #if os(macOS)
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.plainText]
        panel.nameFieldStringValue = name
        panel.title = "Export Debug Log"
        // Dismissing the panel is a cancel, not a failure.
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try text.write(to: url, atomically: true, encoding: .utf8)
            status = "Saved \(url.lastPathComponent)"
        } catch {
            manager.publishError("Debug log export failed \u{2014} \(error.localizedDescription)")
        }
        #else
        // A file, not a string, so the sheet offers Save to Files, Mail and
        // AirDrop with a named attachment. It names lights and LAN addresses,
        // so it lives in its own folder and is deleted when the sheet closes.
        let folder = Self.exportFolder
        let url = folder.appendingPathComponent(name)
        do {
            // Also clears a file left by an export the app was killed during.
            try? FileManager.default.removeItem(at: folder)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try text.write(to: url, atomically: true, encoding: .utf8)
        } catch {
            Self.removeExport()
            manager.publishError("Debug log export failed \u{2014} \(error.localizedDescription)")
            return
        }
        guard presentShareSheet(for: url) else {
            Self.removeExport()
            manager.publishError("Debug log export failed \u{2014} the share sheet could not be shown. Use Copy All instead.")
            return
        }
        #endif
    }

    #if !os(macOS)
    /// The only place an export is written on iOS. Nothing else uses it.
    nonisolated private static var exportFolder: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("DebugLogExport", isDirectory: true)
    }

    nonisolated private static func removeExport() {
        try? FileManager.default.removeItem(at: exportFolder)
    }

    /// False when there is no window to present from, so the caller can say
    /// so instead of doing nothing.
    private func presentShareSheet(for url: URL) -> Bool {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive }
            ?? scenes.first { $0.activationState == .foregroundInactive }
            ?? scenes.first
        guard var presenter = (scene?.keyWindow ?? scene?.windows.first)?.rootViewController else { return false }
        // Settings is itself a sheet; present over whatever is on top.
        while let presented = presenter.presentedViewController { presenter = presented }
        let sheet = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        // Runs once the sheet closes, whether it shared, saved or was
        // cancelled; a destination has its own copy by then.
        sheet.completionWithItemsHandler = { _, _, _, _ in Self.removeExport() }
        if let popover = sheet.popoverPresentationController {
            // iPad shows the sheet as a popover, which needs an anchor.
            popover.sourceView = presenter.view
            popover.sourceRect = CGRect(x: presenter.view.bounds.midX, y: presenter.view.bounds.midY,
                                        width: 0, height: 0)
            popover.permittedArrowDirections = []
        }
        presenter.present(sheet, animated: true)
        return true
    }
    #endif

    // MARK: Formatting

    static func filterTitle(for level: DebugLogEntry.Level) -> String {
        switch level {
        case .debug: return "Everything"
        case .info: return "Info and up"
        case .warning: return "Warnings and errors"
        case .error: return "Errors only"
        }
    }

    static func color(for level: DebugLogEntry.Level) -> Color {
        switch level {
        case .debug: return Polar.meter
        case .info: return Polar.accent
        case .warning: return Polar.pending
        case .error: return Polar.attention
        }
    }

    static func exportFileName(at date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd-HHmm"
        return "LumenDesk-debug-log-\(formatter.string(from: date))"
    }

    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "HH:mm:ss.SSS"
        return formatter
    }()
}
