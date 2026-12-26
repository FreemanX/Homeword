// Proofreading: take the selected text (Accessibility, or a copy as a fallback), ask the proofreading policy to fix or transform
// it, stream paragraph progress into a panel next to the selection, let the user switch modes, toggle individual edits, or tweak
// the result directly, and on Replace paste the result over the selection (the pasteboard is restored afterwards, and the app's
// own undo works).
import AppKit
import SwiftUI

private let editIndexKey = NSAttributedString.Key("HomewordEditIndex")

enum ProofreadModes {
    static let all: [(id: String, title: String)] = [
        ("fix", L("Proofread")),
        ("rewrite", L("Rewrite")),
        ("concise", L("Shorter")),
        ("formal", L("Formal")),
        ("friendly", L("Friendly")),
    ]
}

final class ProofreadModel: ObservableObject {
    enum Phase { case working, result, failed }
    @Published var phase = Phase.working
    @Published var mode = "fix"
    @Published var original = ""
    @Published var corrected = ""
    @Published var changes: [[String: String]] = []
    @Published var rejectedEdits: Set<Int> = []
    @Published var editedText = ""
    @Published var streamingText = ""
    @Published var doneParagraphs = 0
    @Published var totalParagraphs = 0
    @Published var message = ""
    @Published var showResult = false       // editable result instead of the interactive diff
    @Published var width: CGFloat = 540
    @Published var textHeight: CGFloat = 60
    @Published var seconds = 0.0
    @Published var warnings: [String] = []
    var demo = false

    var totalEdits: Int { changes.filter { $0["op"] != "equal" }.count }
    var acceptedEdits: Int {
        changes.enumerated().filter { $0.element["op"] != "equal" && !rejectedEdits.contains($0.offset) }.count
    }
    var effectiveText: String {
        if changes.isEmpty { return corrected }
        return changes.enumerated().map { idx, c in
            if c["op"] == "equal" { return c["b"] ?? "" }
            return rejectedEdits.contains(idx) ? (c["a"] ?? "") : (c["b"] ?? "")
        }.joined()
    }
    var changed: Bool { editedText != original }
    var hasDiffEdits: Bool { totalEdits > 0 }

    func applyResult(corrected: String, changes: [[String: String]], seconds: Double, warnings: [String]) {
        self.corrected = corrected
        self.changes = changes
        self.rejectedEdits = []
        self.editedText = corrected
        self.seconds = seconds
        self.warnings = warnings
    }

    func toggleEdit(_ index: Int) {
        if rejectedEdits.contains(index) { rejectedEdits.remove(index) } else { rejectedEdits.insert(index) }
        editedText = effectiveText
    }
}

/// Interactive diff text view: clicking any changed hunk toggles keeping the original vs applying the change, with per-hunk hover tooltips.
private final class ClickableDiffTextView: NSTextView {
    var onToggle: ((Int) -> Void)?

    override func mouseDown(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        let containerPt = NSPoint(x: pt.x - textContainerOrigin.x, y: pt.y - textContainerOrigin.y)
        if let lm = layoutManager, let tc = textContainer, let storage = textStorage, storage.length > 0 {
            var frac: CGFloat = 0
            let idx = lm.characterIndex(for: containerPt, in: tc, fractionOfDistanceBetweenInsertionPoints: &frac)
            if idx < storage.length, frac < 1.0,
               let editIdx = storage.attribute(editIndexKey, at: idx, effectiveRange: nil) as? Int {
                onToggle?(editIdx)
                return
            }
        }
        super.mouseDown(with: event)
    }
}

private struct DiffScrollView: NSViewRepresentable {
    let changes: [[String: String]]
    let rejectedEdits: Set<Int>
    let onToggle: (Int) -> Void

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = false
        scroll.drawsBackground = false
        scroll.borderType = .noBorder

        let tv = ClickableDiffTextView()
        tv.isEditable = false
        tv.isSelectable = true
        tv.drawsBackground = false
        tv.textContainerInset = NSSize(width: 0, height: 2)
        tv.textContainer?.lineFragmentPadding = 0
        tv.textContainer?.widthTracksTextView = true
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = false
        tv.autoresizingMask = [.width]
        tv.onToggle = onToggle
        scroll.documentView = tv
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let tv = scroll.documentView as? ClickableDiffTextView else { return }
        tv.onToggle = onToggle
        let origin = scroll.contentView.bounds.origin
        let attr = buildAttributedString()
        tv.textStorage?.setAttributedString(attr)
        let width = max(scroll.contentSize.width, 100)
        tv.frame.size.width = width
        tv.textContainer?.containerSize = NSSize(width: width, height: .greatestFiniteMagnitude)
        tv.layoutManager?.ensureLayout(for: tv.textContainer!)
        scroll.contentView.scroll(to: origin)
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    private func buildAttributedString() -> NSAttributedString {
        let out = NSMutableAttributedString()
        let baseFont = NSFont.systemFont(ofSize: NSFont.systemFontSize)
        let boldFont = NSFont.boldSystemFont(ofSize: NSFont.systemFontSize)
        let keepTip = L("Click to keep original")
        let reapplyTip = L("Click to re-apply change")

        for (idx, c) in changes.enumerated() {
            let a = c["a"] ?? "", b = c["b"] ?? ""
            if c["op"] == "equal" {
                out.append(NSAttributedString(string: b, attributes: [.font: baseFont, .foregroundColor: NSColor.labelColor]))
                continue
            }
            if rejectedEdits.contains(idx) {
                if !a.isEmpty {
                    let attrs: [NSAttributedString.Key: Any] = [
                        .font: baseFont,
                        .foregroundColor: NSColor.secondaryLabelColor,
                        .underlineStyle: NSUnderlineStyle.single.rawValue | NSUnderlineStyle.patternDot.rawValue,
                        .backgroundColor: NSColor.quaternaryLabelColor,
                        .toolTip: reapplyTip,
                        .cursor: NSCursor.pointingHand,
                        editIndexKey: idx,
                    ]
                    out.append(NSAttributedString(string: a, attributes: attrs))
                } else if !b.isEmpty {
                    let attrs: [NSAttributedString.Key: Any] = [
                        .font: baseFont,
                        .foregroundColor: NSColor.tertiaryLabelColor,
                        .strikethroughStyle: NSUnderlineStyle.single.rawValue,
                        .backgroundColor: NSColor.quaternaryLabelColor,
                        .toolTip: reapplyTip,
                        .cursor: NSCursor.pointingHand,
                        editIndexKey: idx,
                    ]
                    out.append(NSAttributedString(string: b, attributes: attrs))
                }
            } else {
                if !a.isEmpty {
                    let attrs: [NSAttributedString.Key: Any] = [
                        .font: baseFont,
                        .foregroundColor: NSColor.systemRed,
                        .strikethroughStyle: NSUnderlineStyle.single.rawValue,
                        .backgroundColor: NSColor.systemRed.withAlphaComponent(0.08),
                        .toolTip: keepTip,
                        .cursor: NSCursor.pointingHand,
                        editIndexKey: idx,
                    ]
                    out.append(NSAttributedString(string: a, attributes: attrs))
                }
                if !b.isEmpty {
                    let attrs: [NSAttributedString.Key: Any] = [
                        .font: boldFont,
                        .foregroundColor: NSColor.systemGreen,
                        .backgroundColor: NSColor.systemGreen.withAlphaComponent(0.10),
                        .toolTip: keepTip,
                        .cursor: NSCursor.pointingHand,
                        editIndexKey: idx,
                    ]
                    out.append(NSAttributedString(string: b, attributes: attrs))
                }
            }
        }
        return out
    }
}

/// Lightweight NDJSON streaming client for POST /proofread/stream.
private final class NDJSONStream: NSObject, URLSessionDataDelegate {
    private var session: URLSession?
    private var task: URLSessionDataTask?
    private var buffer = Data()
    private var statusCode = 0
    private var cancelled = false
    private let onEvent: ([String: Any]) -> Void
    private let onFinish: (Int, String?) -> Void

    init(url: URL, body: [String: Any], timeout: TimeInterval = 120,
         onEvent: @escaping ([String: Any]) -> Void,
         onFinish: @escaping (Int, String?) -> Void) {
        self.onEvent = onEvent
        self.onFinish = onFinish
        super.init()
        guard let data = try? JSONSerialization.data(withJSONObject: body) else {
            DispatchQueue.main.async { onFinish(0, "bad request") }
            return
        }
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = timeout
        let s = URLSession(configuration: cfg, delegate: self, delegateQueue: nil)
        self.session = s
        var req = URLRequest(url: url, timeoutInterval: timeout)
        req.httpMethod = "POST"
        req.httpBody = data
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let t = s.dataTask(with: req)
        self.task = t
        t.resume()
    }

    func cancel() {
        cancelled = true
        task?.cancel()
        session?.invalidateAndCancel()
        session = nil
        task = nil
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        statusCode = (response as? HTTPURLResponse)?.statusCode ?? 0
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard statusCode == 200 else { return }
        buffer.append(data)
        while let nl = buffer.firstIndex(of: 0x0A) {
            let line = Data(buffer[..<nl])
            buffer.removeSubrange(...nl)
            if !line.isEmpty, let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any] {
                DispatchQueue.main.async { [weak self] in
                    guard let self, !self.cancelled else { return }
                    self.onEvent(obj)
                }
            }
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if statusCode == 200 && !buffer.isEmpty,
           let obj = try? JSONSerialization.jsonObject(with: buffer) as? [String: Any] {
            buffer.removeAll()
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.cancelled else { return }
                self.onEvent(obj)
            }
        }
        let code = statusCode
        let wasCancelled = cancelled || (error as NSError?)?.code == NSURLErrorCancelled
        let errMsg = wasCancelled ? "cancelled" : error?.localizedDescription
        session.finishTasksAndInvalidate()
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.session = nil
            self.task = nil
            self.onFinish(code, errMsg)
        }
    }
}

struct ProofreadView: View {
    @ObservedObject var model: ProofreadModel
    var switchMode: (String) -> Void
    var replace: () -> Void, copy: () -> Void, cancel: () -> Void

    private var modeBinding: Binding<String> {
        Binding(get: { model.mode }, set: { newMode in
            if newMode != model.mode { switchMode(newMode) }
        })
    }

    private var statusText: String {
        if model.totalEdits == 0 && !model.changed { return L("no changes needed") }
        let dur = String(format: "%.1f s", locale: Interface.locale, model.seconds)
        if model.rejectedEdits.isEmpty {
            return L("%d changes", model.totalEdits) + " · " + dur
        }
        return L("%d of %d changes", model.acceptedEdits, model.totalEdits) + " · " + dur
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Picker(selection: modeBinding) {
                    ForEach(ProofreadModes.all, id: \.id) { m in
                        Text(m.title).tag(m.id)
                    }
                } label: {
                    EmptyView()
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                Spacer(minLength: 4)
                if model.phase == .working { ProgressView().controlSize(.small) }
            }
            if model.phase == .result {
                HStack(spacing: 8) {
                    Text(statusText).font(.caption).foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    if model.hasDiffEdits || model.changed {
                        Picker(selection: $model.showResult) {
                            Text(L("Changes")).tag(false)
                            Text(L("Result")).tag(true)
                        } label: {
                            EmptyView()
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .fixedSize()
                    }
                }
            }
            switch model.phase {
            case .working:
                VStack(alignment: .leading, spacing: 6) {
                    if model.doneParagraphs > 0 && model.totalParagraphs > 0 {
                        Text(L("Paragraph %d of %d…", model.doneParagraphs, model.totalParagraphs))
                            .foregroundStyle(.secondary)
                    } else {
                        Text(L("Asking the on-device model… (%d characters)", model.original.count))
                            .foregroundStyle(.secondary)
                    }
                    if model.totalParagraphs > 1 {
                        ProgressView(value: Double(model.doneParagraphs), total: Double(model.totalParagraphs))
                            .progressViewStyle(.linear)
                    }
                    if !model.streamingText.isEmpty {
                        ScrollView {
                            Text(model.streamingText)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.trailing, 12)
                        }
                        .scrollIndicators(.visible)
                        .frame(height: model.textHeight)
                    }
                }
            case .failed:
                Text(model.message).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            case .result:
                if model.showResult {
                    TextEditor(text: $model.editedText)
                        .font(.body)
                        .scrollContentBackground(.hidden)
                        .padding(6)
                        .background(RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .textBackgroundColor)))
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.25), lineWidth: 1))
                        .frame(height: max(model.textHeight, 60))
                } else {
                    DiffScrollView(changes: model.changes, rejectedEdits: model.rejectedEdits) { idx in
                        model.toggleEdit(idx)
                    }
                    .frame(height: model.textHeight)
                }
                ForEach(model.warnings, id: \.self) { w in
                    Label(w.prefix(1).uppercased() + w.dropFirst(), systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange).font(.callout)
                }
            }
            HStack {
                if model.demo {
                    Text(L("demo: Replace is off")).font(.caption).foregroundStyle(.secondary)
                } else if model.phase == .result && model.showResult {
                    Text(L("⌘Return to replace")).font(.caption).foregroundStyle(.secondary)
                } else if model.phase == .result && model.hasDiffEdits {
                    Text(L("Click any change to keep original")).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button(L("Cancel"), action: cancel).keyboardShortcut(.cancelAction)
                Button(L("Copy"), action: copy).keyboardShortcut("c", modifiers: .command).disabled(model.phase != .result)
                if model.showResult {
                    Button(L("Replace"), action: replace).keyboardShortcut(.return, modifiers: .command)
                        .disabled(model.phase != .result || !model.changed || model.demo)
                } else {
                    Button(L("Replace"), action: replace).keyboardShortcut(.defaultAction)
                        .disabled(model.phase != .result || !model.changed || model.demo)
                }
            }
        }
        .padding(14)
        .frame(width: model.width)
    }
}

/// A panel that can take the keyboard (Return, Esc) without activating the app, so the app being edited stays frontmost.
final class KeyPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

final class Proofreader {
    private struct CachedResult {
        let corrected: String
        let changes: [[String: String]]
        let seconds: Double
        let warnings: [String]
    }

    private let panel: KeyPanel
    private let model = ProofreadModel()
    private var selection: SelectionSnapshot?
    private var targetPid: pid_t = 0, targetBundle = ""
    private var startedAt = CACurrentMediaTime(), answeredAt = CACurrentMediaTime()
    private var task: URLSessionDataTask?
    private var stream: NDJSONStream?
    private var anchor: CGRect?
    private var cache: [String: CachedResult] = [:]

    init() {
        panel = KeyPanel(contentRect: NSRect(x: 0, y: 0, width: 540, height: 160), styleMask: [.titled, .nonactivatingPanel, .fullSizeContentView],
                         backing: .buffered, defer: true)
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isMovableByWindowBackground = true
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        for b in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] { panel.standardWindowButton(b)?.isHidden = true }
        let host = NSHostingView(rootView: ProofreadView(model: model,
                                                         switchMode: { [weak self] m in self?.switchMode(m) },
                                                         replace: { [weak self] in self?.replace() },
                                                         copy: { [weak self] in self?.copy() },
                                                         cancel: { [weak self] in self?.close("cancelled") }))
        host.safeAreaRegions = []                                   // no empty strip where the hidden title bar is
        panel.contentView = host
    }

    var enabled: Bool { Pref.d.bool(forKey: Pref.proofreading) }

    /// Proofread or transform (`fix`, `rewrite`, `concise`, `formal`, `friendly`) the selection in the frontmost app.
    func run(mode: String) {
        guard enabled else { return }
        if panel.isVisible { close("cancelled") }
        startedAt = CACurrentMediaTime()
        DispatchQueue.global(qos: .userInitiated).async {
            if let s = SelectionSnapshot.read() {
                DispatchQueue.main.async { self.begin(mode: mode, s.text, s.pid, s.bundle, s.rect, s) }
                return
            }
            // no accessible selection (some web and Electron apps): copy it, then put the pasteboard back
            DispatchQueue.main.async {
                let saved = Clipboard.save()
                let before = NSPasteboard.general.changeCount
                Keyboard.copy()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                    let text = NSPasteboard.general.changeCount != before ? NSPasteboard.general.string(forType: .string) : nil
                    Clipboard.restore(saved)
                    let app = NSWorkspace.shared.frontmostApplication
                    guard let text, !text.isEmpty else { NSSound.beep(); return }
                    self.begin(mode: mode, text, app?.processIdentifier ?? 0, app?.bundleIdentifier ?? "", nil, nil)
                }
            }
        }
    }

    /// For development: run on a given text, with no target app (Replace is disabled, nothing is logged).
    func demo(text: String, mode: String) {
        if panel.isVisible { close("cancelled") }
        startedAt = CACurrentMediaTime()
        model.demo = true
        begin(mode: mode, text, 0, "", nil, nil)
    }

    private func begin(mode: String, _ text: String, _ pid: pid_t, _ bundle: String, _ rect: CGRect?, _ sel: SelectionSnapshot?) {
        cache.removeAll()
        selection = sel
        anchor = rect
        targetPid = pid
        targetBundle = bundle
        model.original = text
        model.width = text.count > 360 ? 660 : 540
        model.showResult = false
        startMode(mode, initialPlacement: true)
    }

    private func switchMode(_ newMode: String) {
        guard panel.isVisible else { return }
        cancelRequests()
        model.mode = newMode
        if let cached = cache[newMode] {
            model.applyResult(corrected: cached.corrected, changes: cached.changes, seconds: cached.seconds, warnings: cached.warnings)
            model.streamingText = ""
            model.doneParagraphs = 0
            model.totalParagraphs = 0
            model.textHeight = textHeight()
            model.phase = .result
            resize()
            return
        }
        startedAt = CACurrentMediaTime()
        startMode(newMode, initialPlacement: false)
    }

    private func startMode(_ mode: String, initialPlacement: Bool) {
        cancelRequests()
        model.mode = mode
        model.warnings = []
        model.corrected = ""
        model.changes = []
        model.rejectedEdits = []
        model.editedText = ""
        model.streamingText = ""
        model.doneParagraphs = 0
        model.totalParagraphs = 0
        model.textHeight = 60
        model.phase = .working
        if initialPlacement { place(near: anchor) } else { resize() }

        let text = model.original
        guard let url = URL(string: Services.shared.base + "/proofread/stream") else {
            runFallback(mode: mode, text: text)
            return
        }
        var gotDone = false
        stream = NDJSONStream(url: url, body: ["text": text, "mode": mode], timeout: 120, onEvent: { [weak self] obj in
            guard let self, self.panel.isVisible, self.model.mode == mode else { return }
            switch obj["type"] as? String {
            case "start":
                self.model.totalParagraphs = obj["total"] as? Int ?? 0
                self.model.doneParagraphs = 0
                self.resize()
            case "progress":
                self.model.doneParagraphs = obj["done"] as? Int ?? self.model.doneParagraphs
                self.model.totalParagraphs = obj["total"] as? Int ?? self.model.totalParagraphs
                self.model.streamingText = obj["text"] as? String ?? self.model.streamingText
                self.model.textHeight = self.measureHeight(self.model.streamingText)
                self.resize()
            case "done":
                gotDone = true
                self.handleResult(mode: mode, obj, err: nil, initialPlacement: initialPlacement)
            default:
                break
            }
        }, onFinish: { [weak self] statusCode, errMsg in
            guard let self, self.panel.isVisible, self.model.mode == mode else { return }
            if errMsg == "cancelled" || gotDone { return }
            if statusCode == 404 {
                self.runFallback(mode: mode, text: text, initialPlacement: initialPlacement)
                return
            }
            if statusCode == 0 { Services.shared.start() }
            self.handleResult(mode: mode, nil, err: errMsg ?? L("no answer"), initialPlacement: initialPlacement)
        })
    }

    private func runFallback(mode: String, text: String, initialPlacement: Bool = false) {
        task = Services.shared.post("/proofread", ["text": text, "mode": mode], timeout: 120) { [weak self] r, err in
            guard let self, self.panel.isVisible, self.model.mode == mode else { return }
            if err == "cancelled" { return }
            self.handleResult(mode: mode, r, err: err, initialPlacement: initialPlacement)
        }
    }

    private func handleResult(mode: String, _ r: [String: Any]?, err: String?, initialPlacement: Bool) {
        answeredAt = CACurrentMediaTime()
        guard let r, r["ok"] as? Bool == true, let out = r["text"] as? String else {
            model.message = (r?["error"] as? String) ?? err ?? L("no answer")
            model.phase = .failed
            resize()
            return
        }
        let changes = (r["changes"] as? [[String: Any]] ?? []).map { $0.compactMapValues { $0 as? String } }
        let secs = answeredAt - startedAt
        let warnings = r["warnings"] as? [String] ?? []
        cache[mode] = CachedResult(corrected: out, changes: changes, seconds: secs, warnings: warnings)
        model.applyResult(corrected: out, changes: changes, seconds: secs, warnings: warnings)
        model.streamingText = ""
        model.textHeight = textHeight()
        model.phase = .result
        if initialPlacement { place(near: anchor) } else { resize() }
    }

    private func cancelRequests() {
        stream?.cancel()
        stream = nil
        task?.cancel()
        task = nil
    }

    private func place(near rect: CGRect?) {
        resize()
        let size = panel.frame.size
        var origin: CGPoint
        if let rect {
            let r = AX.toCocoa(rect)
            origin = CGPoint(x: r.minX, y: r.minY - size.height - 8)
        } else {
            let m = NSEvent.mouseLocation
            origin = CGPoint(x: m.x - size.width / 2, y: m.y - size.height - 16)
        }
        if let vf = (NSScreen.screens.first { $0.frame.contains(origin) } ?? NSScreen.main)?.visibleFrame {
            if origin.y < vf.minY, let rect { origin.y = AX.toCocoa(rect).maxY + 8 }
            origin.x = min(max(origin.x, vf.minX + 8), vf.maxX - size.width - 8)
            origin.y = min(max(origin.y, vf.minY + 8), vf.maxY - size.height - 8)
        }
        panel.setFrameOrigin(origin)
        panel.makeKeyAndOrderFront(nil)
    }

    private func measureHeight(_ text: String) -> CGFloat {
        let font = NSFont.boldSystemFont(ofSize: NSFont.systemFontSize)
        let h = (text as NSString).boundingRect(with: NSSize(width: model.width - 28 - 14, height: .greatestFiniteMagnitude),
                                                options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: font]).height
        let screen = (NSScreen.main?.visibleFrame.height ?? 800) * 0.6
        return min(max(ceil(h) + 12, 28), screen)
    }

    /// Height of the longer of the two views (the changes show removed words too), capped at 60% of the screen; beyond that it scrolls.
    private func textHeight() -> CGFloat {
        let marked = model.changes.map { c in c["op"] == "equal" ? (c["b"] ?? "") : (c["a"] ?? "") + (c["b"] ?? "") }.joined()
        let text = marked.count > model.corrected.count ? marked : model.corrected
        return measureHeight(text)
    }

    private func resize() {
        guard let v = panel.contentView else { return }
        let top = panel.frame.maxY
        let size = v.fittingSize
        panel.setFrame(NSRect(x: panel.frame.minX, y: top - size.height, width: size.width, height: size.height), display: true)
    }

    private func replace() {
        let text = model.editedText
        close("replaced")
        // back to the app being edited, then paste over its (unchanged) selection
        NSRunningApplication(processIdentifier: targetPid)?.activate()
        let saved = Clipboard.save()
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
            Keyboard.paste()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { Clipboard.restore(saved) }
        }
    }

    private func copy() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(model.editedText, forType: .string)
        close("copied")
    }

    private func close(_ outcome: String) {
        cancelRequests()
        cache.removeAll()
        panel.orderOut(nil)
        if model.demo { model.demo = false; return }
        let failed = model.phase == .failed
        Metrics.shared.log("proofread", ["app": targetBundle, "mode": model.mode, "outcome": failed ? "failed" : model.phase == .working ? "cancelled" : outcome,
                                         "latency_ms": Int((answeredAt - startedAt) * 1000), "chars_in": model.original.count,
                                         "chars_out": model.editedText.count, "edits": model.acceptedEdits])
    }
}
