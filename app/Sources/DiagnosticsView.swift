// In-app diagnostics and troubleshooting window: shows permissions, engine health, and per-app field read outcomes from
// status.json and fields.json (counts, statuses, roles, and bundle info only — never user text or personal paths).
import AppKit
import SwiftUI

enum DiagnosticsWindow {
    private static var window: NSWindow?
    private static var model: DiagnosticsModel?

    static func show() {
        if let w = window {
            model?.refresh()
            NSApp.activate()
            w.makeKeyAndOrderFront(nil)
            return
        }
        let m = DiagnosticsModel()
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 680, height: 540),
                         styleMask: [.titled, .closable, .miniaturizable, .resizable],
                         backing: .buffered, defer: false)
        w.title = L("Homeword Diagnostics")
        w.minSize = NSSize(width: 560, height: 420)
        w.isReleasedWhenClosed = false
        w.contentView = NSHostingView(rootView: DiagnosticsView(model: m))
        w.center()
        model = m
        window = w
        NSApp.activate()
        w.makeKeyAndOrderFront(nil)
    }
}

struct FieldDiagEntry: Identifiable {
    let id: String
    let bundle: String
    let appName: String
    let appIcon: NSImage?
    let style: String
    let outcome: String
    let role: String
    let subrole: String
    let parentRole: String
    let valueSettable: Bool?
    let fallback: String?
    let earlierBlocksChars: Int
    let timestamp: String
    let date: Date?
}

final class DiagnosticsModel: ObservableObject {
    // Permissions
    @Published var axTrusted = AX.trusted(prompt: false)
    @Published var keyTapRunning: Bool?
    @Published var listenAccess = CGPreflightListenEventAccess()
    @Published var postAccess = CGPreflightPostEventAccess()
    @Published var inlinePredictionOn = InlinePrediction.isOn
    @Published var statusTimestamp = ""

    // Engine health
    @Published var engineState = Services.shared.state
    @Published var engineVersion = ""
    @Published var enginePort = EngineConfig.port
    @Published var enginePid = 0
    @Published var modelLoaded = false
    @Published var availability = ""
    @Published var availabilityProblem: String?
    @Published var apiUp = false
    @Published var contextWindow = 0

    // Recent apps (fields.json)
    @Published var fields: [FieldDiagEntry] = []
    @Published var filterText = ""

    // UI feedback
    @Published var copied = false
    @Published var logMessage = ""

    private var supportDir: URL { Metrics.shared.url.deletingLastPathComponent() }

    init() {
        refresh()
    }

    var filteredFields: [FieldDiagEntry] {
        let q = filterText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return fields }
        return fields.filter {
            $0.appName.lowercased().contains(q)
                || $0.bundle.lowercased().contains(q)
                || $0.role.lowercased().contains(q)
                || $0.outcome.lowercased().contains(q)
                || Style.title($0.style).lowercased().contains(q)
        }
    }

    func refresh() {
        logMessage = ""
        loadStatusFile()
        loadFieldsFile()
        loadEngineHealth()
    }

    private func loadStatusFile() {
        axTrusted = AX.trusted(prompt: false)
        listenAccess = CGPreflightListenEventAccess()
        postAccess = CGPreflightPostEventAccess()
        inlinePredictionOn = InlinePrediction.isOn

        let url = supportDir.appendingPathComponent("status.json")
        guard let data = try? Data(contentsOf: url),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            keyTapRunning = nil
            statusTimestamp = ""
            return
        }
        if let v = obj["accessibility"] as? Bool { axTrusted = v }
        keyTapRunning = obj["keyTap"] as? Bool
        if let v = obj["listenAccess"] as? Bool { listenAccess = v }
        if let v = obj["postAccess"] as? Bool { postAccess = v }
        statusTimestamp = obj["t"] as? String ?? ""
    }

    private func loadFieldsFile() {
        let url = supportDir.appendingPathComponent("fields.json")
        guard let data = try? Data(contentsOf: url),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: [String: Any]] else {
            fields = []
            return
        }
        let iso = ISO8601DateFormatter()
        var list: [FieldDiagEntry] = []
        for (bundle, entry) in obj {
            let info = AppInfo.of(bundle)
            let ts = entry["t"] as? String ?? ""
            list.append(FieldDiagEntry(
                id: bundle,
                bundle: bundle,
                appName: info.name,
                appIcon: info.icon,
                style: Style.resolve(bundle: bundle, host: nil),
                outcome: entry["outcome"] as? String ?? "",
                role: entry["role"] as? String ?? "",
                subrole: entry["subrole"] as? String ?? "",
                parentRole: entry["parentRole"] as? String ?? "",
                valueSettable: entry["valueSettable"] as? Bool,
                fallback: entry["fallback"] as? String,
                earlierBlocksChars: entry["earlierBlocksChars"] as? Int ?? 0,
                timestamp: ts,
                date: iso.date(from: ts)
            ))
        }
        fields = list.sorted { a, b in
            if let da = a.date, let db = b.date, da != db { return da > db }
            if a.timestamp != b.timestamp { return a.timestamp > b.timestamp }
            return a.appName.localizedCaseInsensitiveCompare(b.appName) == .orderedAscending
        }
    }

    private func loadEngineHealth() {
        let s = Services.shared
        engineState = s.state
        enginePort = EngineConfig.port
        availabilityProblem = s.availabilityProblem

        s.get("/health", timeout: 2) { [weak self] r, _ in
            guard let self else { return }
            if Services.isEngine(r) {
                self.engineState = .running
                self.engineVersion = r?["version"] as? String ?? ""
                self.enginePort = r?["port"] as? Int ?? EngineConfig.port
                self.enginePid = r?["pid"] as? Int ?? 0
                self.modelLoaded = r?["model"] as? Bool ?? false
                self.availability = r?["availability"] as? String ?? ""
            } else {
                self.engineState = s.state == .starting || s.state == .stopping ? s.state : .stopped
                self.engineVersion = ""
                self.enginePid = 0
                self.modelLoaded = false
                self.availability = ""
            }
            self.availabilityProblem = s.availabilityProblem
        }

        s.checkAPI { [weak self] up, window in
            guard let self else { return }
            self.apiUp = up
            self.contextWindow = window
        }
    }

    func revealEngineLogs() {
        let uid = getuid()
        let paths = ["/tmp/ghostd-\(uid).log", "/tmp/predictd-\(uid).log"]
        let urls = paths.compactMap { p -> URL? in
            FileManager.default.fileExists(atPath: p) ? URL(fileURLWithPath: p) : nil
        }
        if urls.isEmpty {
            logMessage = L("No engine log files found yet.")
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
                self?.logMessage = ""
            }
        } else {
            logMessage = ""
            NSWorkspace.shared.activateFileViewerSelecting(urls)
        }
    }

    /// Privacy-safe diagnostics summary: statuses, versions, roles, and bundle IDs only — never user text or home paths.
    func reportText() -> String {
        let appVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown"
        let appBuild = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
        let osVersion = ProcessInfo.processInfo.operatingSystemVersionString

        var lines: [String] = []
        lines.append("# Homeword Diagnostics")
        lines.append("App: \(appVersion)\(appBuild.isEmpty ? "" : " (\(appBuild))")")
        lines.append("macOS: \(osVersion)")
        lines.append("")
        lines.append("## System & Permissions")
        lines.append("- Accessibility: \(axTrusted ? "allowed" : "not allowed")")
        lines.append("- Keyboard tap: \(keyTapRunning.map { $0 ? "running" : "not running" } ?? "unknown")")
        lines.append("- Input Monitoring: \(listenAccess ? "allowed" : "not allowed")")
        lines.append("- Event Posting: \(postAccess ? "allowed" : "not allowed")")
        lines.append("- macOS Inline Predictions: \(inlinePredictionOn ? "on" : "off")")
        if !statusTimestamp.isEmpty {
            lines.append("- Status updated: \(statusTimestamp)")
        }
        lines.append("")
        lines.append("## Engine")
        lines.append("- State: \(engineStateLabel)")
        if !engineVersion.isEmpty { lines.append("- Version: \(engineVersion)") }
        lines.append("- Port: \(enginePort)")
        lines.append("- On-device model loaded: \(modelLoaded ? "yes" : "no")")
        if !availability.isEmpty { lines.append("- Model availability: \(availability)") }
        lines.append("- OpenAI-compatible API: \(apiUp ? "available" : "not available") (port \(EngineConfig.apiPort))")
        if contextWindow > 0 { lines.append("- Context window: \(contextWindow) tokens") }
        lines.append("")
        lines.append("## Recent Apps (\(fields.count))")
        if fields.isEmpty {
            lines.append("- None recorded yet")
        } else {
            for f in fields {
                var parts: [String] = [
                    "style: \(f.style)",
                    "outcome: \(f.outcome.isEmpty ? "unknown" : f.outcome)",
                ]
                if !f.role.isEmpty { parts.append("role: \(f.role)") }
                if !f.subrole.isEmpty { parts.append("subrole: \(f.subrole)") }
                if !f.parentRole.isEmpty { parts.append("parent: \(f.parentRole)") }
                if let settable = f.valueSettable { parts.append("settable: \(settable ? "yes" : "no")") }
                if let fb = f.fallback { parts.append("fallback: \(fb)") }
                if f.earlierBlocksChars > 0 { parts.append("earlierChars: \(f.earlierBlocksChars)") }
                lines.append("- \(f.appName) (\(f.bundle)) — \(parts.joined(separator: ", "))")
            }
        }
        return lines.joined(separator: "\n")
    }

    private var engineStateLabel: String {
        switch engineState {
        case .running: return "running"
        case .starting: return "starting"
        case .stopping: return "stopping"
        case .stopped: return "stopped"
        case .unknown: return "unknown"
        }
    }

    func copyDiagnostics() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(reportText(), forType: .string)
        copied = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            self?.copied = false
        }
    }
}

struct DiagnosticsView: View {
    @ObservedObject var model: DiagnosticsModel

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    permissionsSection
                    engineSection
                    recentAppsSection
                }
                .padding(16)
            }
            Divider()
            footer
        }
        .frame(minWidth: 560, minHeight: 420)
    }

    // MARK: System & Permissions

    private var permissionsSection: some View {
        diagCard(title: L("System & Permissions")) {
            VStack(alignment: .leading, spacing: 8) {
                statusRow(
                    color: model.axTrusted ? .green : .red,
                    label: L("Accessibility"),
                    value: model.axTrusted ? L("Allowed") : L("Not allowed")
                ) {
                    if !model.axTrusted {
                        Button(L("Open Accessibility Settings")) {
                            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
                        }
                        .controlSize(.small)
                    }
                }

                statusRow(
                    color: model.keyTapRunning == true ? .green : (model.keyTapRunning == nil ? .gray : .red),
                    label: L("Keyboard Tap"),
                    value: model.keyTapRunning == true ? L("Running") : (model.keyTapRunning == nil ? L("Unknown") : L("Not running"))
                ) {
                    EmptyView()
                }

                statusRow(
                    color: model.listenAccess ? .green : .orange,
                    label: L("Input Monitoring"),
                    value: model.listenAccess ? L("Allowed") : L("Not allowed")
                ) {
                    if !model.listenAccess {
                        Button(L("Open Input Monitoring")) {
                            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent")!)
                        }
                        .controlSize(.small)
                    }
                }

                statusRow(
                    color: model.postAccess ? .green : .orange,
                    label: L("Event Posting"),
                    value: model.postAccess ? L("Allowed") : L("Not allowed")
                ) {
                    EmptyView()
                }

                statusRow(
                    color: model.inlinePredictionOn ? .orange : .green,
                    label: L("macOS Inline Predictions"),
                    value: model.inlinePredictionOn ? L("On") : L("Off")
                ) {
                    if model.inlinePredictionOn {
                        Button(L("Open Keyboard Settings")) {
                            InlinePrediction.openSettings()
                        }
                        .controlSize(.small)
                    }
                }
            }
        }
    }

    // MARK: Engine Status

    private var engineSection: some View {
        diagCard(title: L("Engine Status")) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    StatusDot(color: engineColor)
                    Text(model.engineState.title).bold()
                    if !model.engineVersion.isEmpty {
                        Text(L("v%@", model.engineVersion))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(L("Reveal Engine Logs")) {
                        model.revealEngineLogs()
                    }
                    .controlSize(.small)
                    Button(L("Refresh")) {
                        model.refresh()
                    }
                    .controlSize(.small)
                }

                if !model.logMessage.isEmpty {
                    Text(model.logMessage)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if let problem = model.availabilityProblem, model.engineState == .running {
                    Label(problem, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                    GridRow {
                        Text(L("Port")).foregroundStyle(.secondary)
                        Text(String(model.enginePort)).monospacedDigit()
                        Text(L("Model")).foregroundStyle(.secondary)
                        Text(modelAvailabilityLabel)
                    }
                    GridRow {
                        Text(L("OpenAI-compatible API")).foregroundStyle(.secondary)
                        HStack(spacing: 6) {
                            StatusDot(color: model.apiUp ? .green : .red)
                            Text(model.apiUp ? L("Available") : L("Not available"))
                        }
                        Text(L("Context Window")).foregroundStyle(.secondary)
                        Text(model.contextWindow > 0
                             ? L("%@ tokens", model.contextWindow.formatted(.number.locale(Interface.locale)))
                             : "–")
                            .monospacedDigit()
                    }
                }
                .font(.callout)
            }
        }
    }

    private var engineColor: Color {
        switch model.engineState {
        case .running: return .green
        case .starting, .stopping, .unknown: return .yellow
        case .stopped: return .red
        }
    }

    private var modelAvailabilityLabel: String {
        if model.availability == "available" || model.modelLoaded {
            return L("Available")
        }
        if !model.availability.isEmpty {
            return model.availability
        }
        return model.engineState == .running ? L("Not loaded") : "–"
    }

    // MARK: Recent Apps

    private var recentAppsSection: some View {
        diagCard(title: L("Recent Apps — Why isn't it suggesting here?")) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    TextField(L("Filter by app, role, or status…"), text: $model.filterText)
                        .textFieldStyle(.roundedBorder)
                    Button(L("Refresh")) {
                        model.refresh()
                    }
                    .controlSize(.small)
                }

                if model.filteredFields.isEmpty {
                    Text(model.fields.isEmpty
                         ? L("No app field reads recorded yet. Type in another app and refresh.")
                         : L("No apps match your filter."))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 8)
                } else {
                    VStack(spacing: 0) {
                        ForEach(Array(model.filteredFields.enumerated()), id: \.element.id) { idx, entry in
                            if idx > 0 { Divider() }
                            appRow(entry)
                        }
                    }
                    .background(Color(nsColor: .textBackgroundColor))
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.primary.opacity(0.08), lineWidth: 1))
                }
            }
        }
    }

    private func appRow(_ entry: FieldDiagEntry) -> some View {
        HStack(alignment: .center, spacing: 10) {
            if let icon = entry.appIcon {
                Image(nsImage: icon)
                    .resizable()
                    .frame(width: 22, height: 22)
            } else {
                Image(systemName: "app")
                    .frame(width: 22, height: 22)
                    .foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(entry.appName)
                        .font(.callout.weight(.medium))
                        .lineLimit(1)
                    Text(Style.title(entry.style))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Color.secondary.opacity(0.12))
                        .clipShape(RoundedRectangle(cornerRadius: 4))
                }
                if !entry.role.isEmpty || !entry.parentRole.isEmpty {
                    Text(roleDetail(entry))
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            .help(entry.bundle)

            Spacer()

            outcomeBadge(entry)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
    }

    private func roleDetail(_ entry: FieldDiagEntry) -> String {
        var parts: [String] = []
        if !entry.role.isEmpty { parts.append(entry.role) }
        if !entry.subrole.isEmpty { parts.append(entry.subrole) }
        if !entry.parentRole.isEmpty { parts.append("in " + entry.parentRole) }
        if let settable = entry.valueSettable { parts.append(settable ? "settable" : "read-only") }
        return parts.joined(separator: " · ")
    }

    private func outcomeBadge(_ entry: FieldDiagEntry) -> some View {
        let (text, color) = badgeInfo(entry)
        return Text(text)
            .font(.caption.weight(.medium))
            .foregroundStyle(color)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(color.opacity(0.12))
            .clipShape(Capsule())
    }

    private func badgeInfo(_ entry: FieldDiagEntry) -> (String, Color) {
        if entry.outcome == "ok" {
            return (L("Readable"), .green)
        }
        if entry.fallback == "typed keys" {
            return (L("Typed-keys fallback"), .blue)
        }
        if entry.outcome == "secure field" {
            return (L("Password field (skipped)"), .secondary)
        }
        if entry.outcome == "selection" {
            return (L("Text selected"), .secondary)
        }
        if entry.outcome == "composing" {
            return (L("Input method composing"), .secondary)
        }
        let reason: String
        switch entry.outcome {
        case "not a text field": reason = L("Not a text field")
        case "no caret": reason = L("No caret")
        case "unreadable": reason = L("Unreadable")
        case "no focus": reason = L("No focused field")
        case "caret out of range": reason = L("Caret out of range")
        default: reason = entry.outcome.isEmpty ? L("Unknown") : entry.outcome
        }
        if !entry.role.isEmpty {
            return (L("%@ (%@)", reason, entry.role), .orange)
        }
        return (reason, .orange)
    }

    // MARK: Footer

    private var footer: some View {
        HStack(spacing: 12) {
            Text(L("Diagnostics contain only statuses, element roles, and app names — never your text."))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer()
            Button(model.copied ? L("Copied") : L("Copy Diagnostics")) {
                model.copyDiagnostics()
            }
            .buttonStyle(.borderedProminent)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    // MARK: Helpers

    private func statusRow<Action: View>(color: Color, label: String, value: String, @ViewBuilder action: () -> Action) -> some View {
        HStack(spacing: 8) {
            StatusDot(color: color)
            Text(label)
            Spacer()
            Text(value)
                .foregroundStyle(.secondary)
                .font(.callout)
            action()
        }
    }

    private func diagCard<Content: View>(title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.headline)
            content()
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .controlBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.primary.opacity(0.08), lineWidth: 1))
    }
}
