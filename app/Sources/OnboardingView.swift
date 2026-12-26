// First-run welcome window and interactive sandbox: walks through Accessibility permission, macOS inline predictive text, and
// lets the user try live next-word suggestions and proofreading right inside Homeword (since the global predictor skips
// Homeword's own windows).
import AppKit
import Carbon.HIToolbox
import SwiftUI

enum OnboardingWindow {
    static let completedKey = "onboardingCompleted"
    private static var window: NSWindow?
    private static var controller: OnboardingWindowController?

    static var isCompleted: Bool {
        get { UserDefaults.standard.bool(forKey: completedKey) }
        set { UserDefaults.standard.set(newValue, forKey: completedKey) }
    }

    static func showIfNeeded() {
        guard !isCompleted else { return }
        show()
    }

    static func show() {
        if let w = window {
            controller?.activate()
            NSApp.activate()
            w.makeKeyAndOrderFront(nil)
            return
        }
        let model = OnboardingModel()
        let ctrl = OnboardingWindowController(model: model)
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 560),
                         styleMask: [.titled, .closable, .miniaturizable],
                         backing: .buffered, defer: false)
        w.title = L("Welcome to Homeword")
        w.isReleasedWhenClosed = false
        w.delegate = ctrl
        w.contentView = NSHostingView(rootView: OnboardingView(model: model, close: { w.close() }))
        w.center()
        ctrl.window = w
        window = w
        controller = ctrl
        ctrl.activate()
        NSApp.activate()
        w.makeKeyAndOrderFront(nil)
    }
}

private final class OnboardingWindowController: NSObject, NSWindowDelegate {
    let model: OnboardingModel
    weak var window: NSWindow?
    private var keyMonitor: Any?

    init(model: OnboardingModel) {
        self.model = model
    }

    func activate() {
        model.startPolling()
        installKeyMonitor()
    }

    func windowWillClose(_ notification: Notification) {
        model.stopPolling()
        removeKeyMonitor()
    }

    private func installKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, let w = self.window, event.window === w else { return event }
            let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
            if event.keyCode == UInt16(kVK_Tab) && mods.isEmpty && !self.model.suggestion.isEmpty,
               let editor = w.firstResponder as? NSTextView, editor.string == self.model.sandboxText {
                self.model.acceptWord()
                return nil
            }
            return event
        }
    }

    private func removeKeyMonitor() {
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
            keyMonitor = nil
        }
    }

    deinit {
        removeKeyMonitor()
    }
}

final class OnboardingModel: ObservableObject {
    enum ProofreadPhase { case idle, working, result, failed }

    @Published var axTrusted = AX.trusted(prompt: false)
    @Published var listenAccess = CGPreflightListenEventAccess()
    @Published var inlinePredictionOn = InlinePrediction.isOn
    @Published var engineState = Services.shared.state
    @Published var stoppedByUser = Services.shared.stoppedByUser
    @Published var availabilityProblem = Services.shared.availabilityProblem

    // Typing sandbox
    @Published var sandboxText = L("Thanks for sending over the ")
    @Published var suggestion = ""
    @Published var isPredicting = false
    @Published var predictError: String?

    // Proofread sandbox
    @Published var proofreadInput = L("i dont think we shoud ship this befor friday, their are still to many open bugs.")
    @Published var proofreadPhase = ProofreadPhase.idle
    @Published var proofreadCorrected = ""
    @Published var proofreadChanges: [[String: String]] = []
    @Published var proofreadError = ""

    private var timer: Timer?
    private var activeObserver: NSObjectProtocol?
    private var debounceWork: DispatchWorkItem?
    private var predictTask: URLSessionDataTask?
    private var proofreadTask: URLSessionDataTask?
    private var predictSeq = 0
    private var requestedInitial = false

    func startPolling() {
        refreshStatus()
        if !requestedInitial {
            requestedInitial = true
            schedulePredict(delay: 0.3)
        }
        if timer == nil {
            timer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
                self?.refreshStatus()
            }
        }
        if activeObserver == nil {
            activeObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
            ) { [weak self] _ in
                self?.refreshStatus()
            }
        }
    }

    func stopPolling() {
        timer?.invalidate()
        timer = nil
        if let obs = activeObserver {
            NotificationCenter.default.removeObserver(obs)
            activeObserver = nil
        }
        debounceWork?.cancel()
        predictTask?.cancel()
        proofreadTask?.cancel()
    }

    deinit {
        stopPolling()
    }

    func refreshStatus() {
        axTrusted = AX.trusted(prompt: false)
        listenAccess = CGPreflightListenEventAccess()
        inlinePredictionOn = InlinePrediction.isOn
        let s = Services.shared
        let prevState = engineState
        if s.state != .starting && s.state != .stopping {
            s.check(autostart: true)
        }
        engineState = s.state
        stoppedByUser = s.stoppedByUser
        availabilityProblem = s.availabilityProblem
        if prevState != .running && engineState == .running && suggestion.isEmpty && !isPredicting {
            schedulePredict(delay: 0.1)
        }
    }

    // MARK: Typing sandbox

    func sandboxTextChanged(_ newText: String) {
        predictError = nil
        schedulePredict(delay: 0.18)
    }

    func schedulePredict(delay: TimeInterval) {
        debounceWork?.cancel()
        predictTask?.cancel()
        let text = sandboxText
        guard text.trimmingCharacters(in: .whitespacesAndNewlines).count >= 3 else {
            suggestion = ""
            isPredicting = false
            return
        }
        let work = DispatchWorkItem { [weak self] in
            self?.runPredict(for: text)
        }
        debounceWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func runPredict(for text: String) {
        predictSeq += 1
        let mySeq = predictSeq
        isPredicting = true
        predictError = nil
        let body: [String: Any] = [
            "app": "notes",
            "context": "general",
            "text": String(text.suffix(2000)),
            "stream": "onboarding",
        ]
        predictTask = Services.shared.post("/predict", body, timeout: 10) { [weak self] r, err in
            guard let self, mySeq == self.predictSeq else { return }
            self.isPredicting = false
            self.engineState = Services.shared.state
            self.availabilityProblem = Services.shared.availabilityProblem
            guard let r, r["ok"] as? Bool == true else {
                let msg = (r?["error"] as? String) ?? err
                if msg != "cancelled" {
                    self.suggestion = ""
                    self.predictError = msg
                }
                return
            }
            self.suggestion = r["suggestion"] as? String ?? ""
        }
    }

    /// Split the current suggestion into the highlighted next word (completed if mid-word) and dimmed remaining words.
    var suggestionParts: (word: String, rest: String)? {
        guard !suggestion.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        let partial = suggestion.first.map { !$0.isWhitespace } == true ? trailingWord(sandboxText) : ""
        let trimmed = suggestion.drop(while: \.isWhitespace)
        let end = trimmed.firstIndex(where: \.isWhitespace) ?? trimmed.endIndex
        let word = partial + trimmed[..<end]
        let rest = trimmed[end...].trimmingCharacters(in: .whitespaces)
        return (word, rest)
    }

    func acceptWord() {
        let piece = firstWord(suggestion)
        guard !piece.isEmpty else { return }
        let rest = suggestion.dropFirst(piece.count)
        let addSpace = Pref.d.bool(forKey: Pref.spaceAfterWord) && (rest.isEmpty || rest.first == " ")
        let insert = addSpace ? piece + " " : piece
        sandboxText += insert
        suggestion.removeFirst(min(insert.count, suggestion.count))
        schedulePredict(delay: 0.08)
    }

    func acceptAll() {
        guard !suggestion.isEmpty else { return }
        let addSpace = Pref.d.bool(forKey: Pref.spaceAfterWord) && !suggestion.hasSuffix(" ")
        sandboxText += suggestion + (addSpace ? " " : "")
        suggestion = ""
        schedulePredict(delay: 0.08)
    }

    private func firstWord(_ g: String) -> String {
        let lead = g.prefix(while: \.isWhitespace)
        return String(lead + g.dropFirst(lead.count).prefix(while: { !$0.isWhitespace }))
    }

    private func trailingWord(_ t: String) -> String {
        guard let last = t.last, !last.isWhitespace else { return "" }
        let rev = t.reversed().prefix(while: { !$0.isWhitespace })
        return String(rev.reversed())
    }

    // MARK: Proofread sandbox

    func runProofread() {
        let text = proofreadInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        proofreadTask?.cancel()
        proofreadPhase = .working
        proofreadError = ""
        proofreadChanges = []
        proofreadCorrected = ""
        proofreadTask = Services.shared.post("/proofread", ["text": proofreadInput, "mode": "fix"], timeout: 60) { [weak self] r, err in
            guard let self else { return }
            self.engineState = Services.shared.state
            guard let r, r["ok"] as? Bool == true, let out = r["text"] as? String else {
                let msg = (r?["error"] as? String) ?? err ?? L("no answer")
                if msg != "cancelled" {
                    self.proofreadError = msg
                    self.proofreadPhase = .failed
                }
                return
            }
            self.proofreadCorrected = out
            self.proofreadChanges = (r["changes"] as? [[String: Any]] ?? []).map { $0.compactMapValues { $0 as? String } }
            self.proofreadPhase = .result
        }
    }

    var proofreadDiff: AttributedString {
        var out = AttributedString()
        for c in proofreadChanges {
            let a = c["a"] ?? "", b = c["b"] ?? ""
            switch c["op"] {
            case "equal":
                out += AttributedString(b)
            default:
                if !a.isEmpty {
                    var del = AttributedString(a)
                    del.strikethroughStyle = .single
                    del.foregroundColor = .red
                    out += del
                }
                if !b.isEmpty {
                    var ins = AttributedString(b)
                    ins.foregroundColor = .green
                    ins.font = .body.bold()
                    out += ins
                }
            }
        }
        return out
    }
}

struct OnboardingView: View {
    @ObservedObject var model: OnboardingModel
    var close: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    accessibilityCard
                    inlinePredictionCard
                    sandboxCard
                }
                .padding(20)
            }
            Divider()
            footer
        }
        .frame(width: 640, height: 560)
    }

    private var header: some View {
        HStack(spacing: 14) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 52, height: 52)
            VStack(alignment: .leading, spacing: 3) {
                Text(L("Welcome to Homeword"))
                    .font(.title2.bold())
                Text(L("On-device next-word suggestions and proofreading. Your words never leave this Mac."))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 16)
    }

    // MARK: Step 1 — Accessibility

    private var accessibilityCard: some View {
        stepCard(number: 1, done: model.axTrusted && model.listenAccess, title: L("Grant Accessibility Permission")) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    if model.axTrusted {
                        Label(L("Accessibility: allowed"), systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                            .font(.callout.weight(.medium))
                    } else {
                        Label(L("Not allowed yet"), systemImage: "exclamationmark.circle.fill")
                            .foregroundStyle(.orange)
                            .font(.callout.weight(.medium))
                    }
                    Spacer()
                    if !model.axTrusted {
                        Button(L("Open Accessibility Settings")) {
                            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
                        }
                    }
                }
                Text(L("Homeword needs Accessibility permission to read the active text field, listen for Tab, and insert accepted words."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                if model.axTrusted && !model.listenAccess {
                    HStack(spacing: 8) {
                        Label(L("Input Monitoring may also be required for key detection on this Mac."), systemImage: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        Button(L("Open Input Monitoring")) {
                            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent")!)
                        }
                        .controlSize(.small)
                    }
                    .padding(.top, 2)
                }
            }
        }
    }

    // MARK: Step 2 — macOS Inline Predictions

    @ViewBuilder
    private var inlinePredictionCard: some View {
        if model.inlinePredictionOn {
            stepCard(number: 2, done: false, title: L("Turn Off macOS Inline Predictions")) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Label(L("Currently turned on"), systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                            .font(.callout.weight(.medium))
                        Spacer()
                        Button(L("Open Keyboard Settings")) {
                            InlinePrediction.openSettings()
                        }
                    }
                    Text(L("macOS shows its own inline suggestions in many apps. Turning off \"Show inline predictive text\" under Text Input avoids duplicate suggestions and Tab clashes."))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        } else {
            HStack(spacing: 10) {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .font(.title3)
                Text(L("macOS inline predictions are off"))
                    .font(.callout.weight(.medium))
                Spacer()
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(Color(nsColor: .controlBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.primary.opacity(0.08), lineWidth: 1))
        }
    }

    // MARK: Step 3 — Interactive Sandbox

    private var sandboxCard: some View {
        stepCard(number: 3, done: false, title: L("Try It Right Here")) {
            VStack(alignment: .leading, spacing: 12) {
                if model.engineState != .running {
                    HStack(spacing: 8) {
                        if model.engineState == .starting || model.engineState == .unknown {
                            ProgressView().controlSize(.small)
                            Text(L("Starting engine…"))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else {
                            StatusDot(color: .orange)
                            Text(L("Engine is not running yet."))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button(L("Start Engine")) {
                                Services.shared.start(force: true)
                                model.refreshStatus()
                            }
                            .controlSize(.small)
                        }
                    }
                } else if let problem = model.availabilityProblem {
                    Label(problem, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }

                // Typing sandbox
                VStack(alignment: .leading, spacing: 6) {
                    Text(L("Next-word suggestions"))
                        .font(.subheadline.weight(.medium))
                    TextField(L("Type a sentence to see a live suggestion…"), text: $model.sandboxText)
                        .textFieldStyle(.roundedBorder)
                        .onChange(of: model.sandboxText) { _, newVal in
                            model.sandboxTextChanged(newVal)
                        }

                    HStack(spacing: 8) {
                        if let parts = model.suggestionParts {
                            HStack(spacing: 0) {
                                Text(parts.word)
                                    .font(.body.weight(.semibold))
                                    .foregroundStyle(Color.accentColor)
                                if !parts.rest.isEmpty {
                                    Text(" " + parts.rest)
                                        .font(.body)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Color.accentColor.opacity(0.08))
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                        } else if model.isPredicting {
                            ProgressView().controlSize(.small)
                            Text(L("Predicting…"))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else if let err = model.predictError {
                            Text(err)
                                .font(.caption)
                                .foregroundStyle(.red)
                                .lineLimit(1)
                        } else {
                            Text(L("Type a few words to see a suggestion."))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button(L("Accept Word (Tab)")) {
                            model.acceptWord()
                        }
                        .controlSize(.small)
                        .disabled(model.suggestionParts == nil)

                        Button(L("Accept All")) {
                            model.acceptAll()
                        }
                        .controlSize(.small)
                        .disabled(model.suggestionParts == nil)
                    }
                }

                Divider()

                // Proofread sandbox
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(L("Proofread a sentence"))
                            .font(.subheadline.weight(.medium))
                        Spacer()
                        Button(L("Try Proofread")) {
                            model.runProofread()
                        }
                        .controlSize(.small)
                        .disabled(model.proofreadPhase == .working || model.proofreadInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                    TextField(L("Enter text with typos to proofread…"), text: $model.proofreadInput, axis: .vertical)
                        .textFieldStyle(.roundedBorder)
                        .lineLimit(2...4)

                    switch model.proofreadPhase {
                    case .idle:
                        EmptyView()
                    case .working:
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.small)
                            Text(L("Proofreading on this Mac…"))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    case .failed:
                        Text(model.proofreadError)
                            .font(.caption)
                            .foregroundStyle(.red)
                            .fixedSize(horizontal: false, vertical: true)
                    case .result:
                        Group {
                            if model.proofreadCorrected == model.proofreadInput {
                                Text(L("No changes needed."))
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                            } else {
                                Text(model.proofreadDiff)
                                    .textSelection(.enabled)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)
                        .background(Color(nsColor: .textBackgroundColor))
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.primary.opacity(0.08), lineWidth: 1))
                    }
                }
            }
        }
    }

    private var footer: some View {
        HStack {
            Button(L("Open Settings…")) {
                NotificationCenter.default.post(name: Notification.Name("HomewordShowSettings"), object: nil)
            }
            Spacer()
            Button(L("Get Started")) {
                OnboardingWindow.isCompleted = true
                close()
            }
            .keyboardShortcut(.defaultAction)
            .buttonStyle(.borderedProminent)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }

    private func stepCard<Content: View>(number: Int, done: Bool, title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                if done {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                        .font(.title3)
                } else {
                    Text("\(number)")
                        .font(.caption.bold())
                        .foregroundStyle(.white)
                        .frame(width: 20, height: 20)
                        .background(Color.accentColor)
                        .clipShape(Circle())
                }
                Text(title)
                    .font(.headline)
                Spacer()
            }
            content()
        }
        .padding(14)
        .background(Color(nsColor: .controlBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.primary.opacity(0.08), lineWidth: 1))
    }
}
