// Homeword: a menu bar app that brings next-word suggestions and proofreading to every text field, on top of the local engine
// (the policies' HTTP server and predictd, Apple's on-device model): your words never leave the Mac. No Dock icon; its only window
// is Settings.
import AppKit
import SwiftUI

@main
struct HomewordApp {
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var status: NSStatusItem!
    private let tap = KeyTap()
    private let predictor = Predictor()
    private let proofreader = Proofreader()
    private var settings: NSWindow?
    private let nav = SettingsNav()
    private var tapRunning = false, axTrusted = false, askedListen = false
    private var permissionTimer: Timer?
    private var lastApp: (bundle: String, name: String, host: String?)?

    func applicationDidFinishLaunching(_ note: Notification) {
        Pref.migrate()
        Bundled.prepare()
        Pref.register()
        ActionsPalette.shared.proofreader = proofreader
        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        let icon = NSImage(named: "MenuBarIcon") ?? NSImage(systemSymbolName: "house", accessibilityDescription: nil)
        icon?.isTemplate = true                                 // black on transparent: macOS tints it for the menu bar
        icon?.accessibilityDescription = "Homeword"
        status.button?.image = icon
        let menu = NSMenu()
        menu.delegate = self
        status.menu = menu

        if let front = NSWorkspace.shared.frontmostApplication,
           let bundle = front.bundleIdentifier, !bundle.isEmpty, bundle != Bundle.main.bundleIdentifier {
            lastApp = (bundle: bundle, name: front.localizedName ?? AppInfo.of(bundle).name, host: nil)
        }
        predictor.onSnoozeChange = { [weak self] in self?.updateIcon() }
        predictor.onActiveAppContext = { [weak self] bundle, host in
            guard let self, !bundle.isEmpty, bundle != Bundle.main.bundleIdentifier else { return }
            if self.lastApp?.bundle == bundle {
                self.lastApp?.host = host
            } else {
                self.lastApp = (bundle: bundle, name: AppInfo.of(bundle).name, host: host)
            }
        }

        tap.onKey = { [weak self] k in self?.key(k) ?? .pass }
        tap.onMouseDown = { [weak self] p in self?.predictor.mouseDown(at: p) }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] n in
            guard let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            let bundle = app.bundleIdentifier ?? ""
            if !bundle.isEmpty && bundle != Bundle.main.bundleIdentifier {
                self?.lastApp = (bundle: bundle, name: app.localizedName ?? AppInfo.of(bundle).name, host: nil)
            }
            self?.predictor.appChanged(pid: app.processIdentifier, bundle: bundle)
        }
        Services.shared.onChange = { [weak self] in self?.updateIcon() }
        Services.shared.check()
        startTap(prompt: true)

        NotificationCenter.default.addObserver(forName: Notification.Name("HomewordShowOnboarding"), object: nil, queue: .main) { _ in
            OnboardingWindow.show()
        }
        NotificationCenter.default.addObserver(forName: Notification.Name("HomewordShowDiagnostics"), object: nil, queue: .main) { _ in
            DiagnosticsWindow.show()
        }
        NotificationCenter.default.addObserver(forName: Notification.Name("HomewordShowSettings"), object: nil, queue: .main) { [weak self] _ in
            self?.showSettings(tab: "general")
        }

        // for development: `open Homeword.app --args -show prompts` opens a Settings tab, `-demoProofread file` runs the
        // proofread panel on a file's text (no selection, Replace disabled), `-showOnboarding 1`, `-showDiagnostics 1`, `-demoPalette 1`
        let args = UserDefaults(suiteName: UserDefaults.argumentDomain)
        var devLaunch = false
        if let tab = args?.string(forKey: "show") { showSettings(tab: tab); devLaunch = true }
        if let path = args?.string(forKey: "demoProofread"), let text = try? String(contentsOfFile: path, encoding: .utf8) {
            proofreader.demo(text: text, mode: args?.string(forKey: "demoMode") ?? "fix")
            devLaunch = true
        }
        if args?.object(forKey: "showOnboarding") != nil { OnboardingWindow.show(); devLaunch = true }
        if args?.object(forKey: "showDiagnostics") != nil { DiagnosticsWindow.show(); devLaunch = true }
        if args?.object(forKey: "demoPalette") != nil { ActionsPalette.shared.demo(); devLaunch = true }

        if !devLaunch {
            if !OnboardingWindow.isCompleted {
                OnboardingWindow.showIfNeeded()
            } else {
                remindInlinePrediction()
            }
        }
    }

    func applicationWillTerminate(_ note: Notification) { Metrics.shared.flushKeys() }

    /// Once: if macOS's own inline predictive text is on, explain the clash and offer its settings (the menu and Settings keep
    /// showing it while it stays on).
    private func remindInlinePrediction() {
        guard InlinePrediction.isOn, !Pref.d.bool(forKey: Pref.inlinePredictionReminded) else { return }
        Pref.d.set(true, forKey: Pref.inlinePredictionReminded)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            let a = NSAlert()
            a.messageText = L("Turn off macOS inline predictive text?")
            a.informativeText = L("macOS shows its own inline suggestions in many apps. With both on you see two suggestions, and Tab may "
                                  + "go to either. In Keyboard settings, open Text Input and turn off \"Show inline predictive text\".")
            a.addButton(withTitle: L("Open Keyboard Settings"))
            a.addButton(withTitle: L("Not Now"))
            NSApp.activate()
            if a.runModal() == .alertFirstButtonReturn { InlinePrediction.openSettings() }
        }
    }

    /// Reading fields needs the Accessibility permission, the keyboard tap needs it too (and on some systems Input Monitoring);
    /// until both work, check again every 2 s.
    private func startTap(prompt: Bool) {
        axTrusted = AX.trusted(prompt: prompt)
        if axTrusted && !tapRunning {
            tapRunning = tap.start()
            if !tapRunning && !askedListen { askedListen = true; CGRequestListenEventAccess() }
        }
        writeStatus()
        updateIcon()
        if axTrusted && tapRunning {
            permissionTimer?.invalidate()
            permissionTimer = nil
        } else if permissionTimer == nil {
            permissionTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.startTap(prompt: false) }
        }
    }

    /// Permission state for troubleshooting (status.json next to the metrics; no user data).
    private func writeStatus() {
        let o: [String: Any] = ["accessibility": axTrusted, "keyTap": tapRunning, "listenAccess": CGPreflightListenEventAccess(),
                                "postAccess": CGPreflightPostEventAccess(), "bundlePath": Bundle.main.bundlePath,
                                "t": ISO8601DateFormatter().string(from: Date())]
        let url = Metrics.shared.url.deletingLastPathComponent().appendingPathComponent("status.json")
        try? JSONSerialization.data(withJSONObject: o, options: [.prettyPrinted, .sortedKeys]).write(to: url)
    }

    private func key(_ k: KeyPress) -> TapDecision {
        if Hotkey.recording { return .pass }                    // Settings is recording a new shortcut
        if Hotkey.load(Pref.togglePredictionsKey).matches(k) { togglePredictions(); return .consume }
        if proofreader.enabled {
            if Hotkey.load(Pref.proofreadKey).matches(k) { proofreader.run(mode: "fix"); return .consume }
            if Hotkey.load(Pref.rewriteKey).matches(k) { proofreader.run(mode: "rewrite"); return .consume }
            if Hotkey.load(Pref.actionsPaletteKey).matches(k) { ActionsPalette.shared.open(); return .consume }
        }
        return predictor.key(k)
    }

    private func updateIcon() {
        let ok = tapRunning && Services.shared.state != .stopped
        status.button?.appearsDisabled = !ok || !Pref.d.bool(forKey: Pref.predictions) || predictor.isSnoozed
    }

    // MARK: menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let (toggleCh, toggleMods) = Hotkey.load(Pref.togglePredictionsKey).menuEquivalent
        let predict = NSMenuItem(title: L("Predict While Typing"), action: #selector(togglePredictions), keyEquivalent: toggleCh)
        predict.keyEquivalentModifierMask = toggleMods
        predict.state = Pref.d.bool(forKey: Pref.predictions) ? .on : .off
        menu.addItem(predict)
        if let until = predictor.snoozedUntil, until > Date() {
            let f = DateFormatter()
            f.dateStyle = .none
            f.timeStyle = .short
            menu.addItem(NSMenuItem(title: L("Resume (paused until %@)", f.string(from: until)),
                                    action: #selector(resumeFromSnooze), keyEquivalent: ""))
        } else if Pref.d.bool(forKey: Pref.predictions) {
            let pauseItem = NSMenuItem(title: L("Pause Suggestions"), action: nil, keyEquivalent: "")
            let sub = NSMenu()
            let p15 = NSMenuItem(title: L("Pause for 15 Minutes"), action: #selector(pause15Minutes), keyEquivalent: "")
            p15.target = self
            let p60 = NSMenuItem(title: L("Pause for 1 Hour"), action: #selector(pause1Hour), keyEquivalent: "")
            p60.target = self
            sub.addItem(p15)
            sub.addItem(p60)
            pauseItem.submenu = sub
            menu.addItem(pauseItem)
        }
        if let app = lastApp {
            let resolved = Style.resolve(bundle: app.bundle, host: app.host)
            let auto = Style.automatic(bundle: app.bundle, host: app.host)
            let choice = Style.userChoices[app.bundle]
            let appItem = NSMenuItem(title: L("Active app: %@ (%@)", app.name, Style.title(resolved)), action: nil, keyEquivalent: "")
            let sub = NSMenu()
            let autoItem = NSMenuItem(title: L("Automatic (%@)", Style.title(auto)), action: #selector(chooseActiveAppStyle(_:)), keyEquivalent: "")
            autoItem.target = self
            autoItem.representedObject = "auto"
            autoItem.state = (choice == nil || choice == "auto") ? .on : .off
            sub.addItem(autoItem)
            sub.addItem(.separator())
            for s in Style.all {
                let item = NSMenuItem(title: Style.title(s), action: #selector(chooseActiveAppStyle(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = s
                item.state = choice == s ? .on : .off
                sub.addItem(item)
            }
            sub.addItem(.separator())
            let offItem = NSMenuItem(title: Style.title("off"), action: #selector(chooseActiveAppStyle(_:)), keyEquivalent: "")
            offItem.target = self
            offItem.representedObject = "off"
            offItem.state = choice == "off" ? .on : .off
            sub.addItem(offItem)
            appItem.submenu = sub
            menu.addItem(appItem)
        }
        for (title, sel, key) in [(L("Proofread Selection"), #selector(proofreadSelection), Pref.proofreadKey),
                                  (L("Rewrite Selection"), #selector(rewriteSelection), Pref.rewriteKey),
                                  (L("Writing Actions…"), #selector(showActionsPalette), Pref.actionsPaletteKey)] {
            let (ch, mods) = Hotkey.load(key).menuEquivalent
            let item = NSMenuItem(title: title, action: sel, keyEquivalent: ch)
            item.keyEquivalentModifierMask = mods
            menu.addItem(item)
        }
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: axTrusted ? L("Accessibility: allowed") : L("Accessibility: not allowed (click to open Settings)"),
                                action: axTrusted ? nil : #selector(openAccessibility), keyEquivalent: ""))
        if axTrusted && !tapRunning {
            menu.addItem(NSMenuItem(title: L("Keyboard: blocked (click to allow in Input Monitoring)"), action: #selector(openInputMonitoring), keyEquivalent: ""))
        }
        if Pref.d.bool(forKey: Pref.predictions) && InlinePrediction.isOn {
            let item = NSMenuItem(title: L("macOS inline predictions are on (click to open Keyboard settings)"),
                                  action: #selector(openKeyboardSettings), keyEquivalent: "")
            item.image = NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: nil)
            menu.addItem(item)
        }
        let e = Services.shared
        let engine = e.state == .stopped ? (e.stoppedByUser ? L("Engine: stopped (click to start)") : L("Engine: stopped, starts when needed (click to start)"))
            : L("Engine: %@", e.state.title)
        menu.addItem(NSMenuItem(title: engine, action: e.state == .stopped ? #selector(startServices) : nil, keyEquivalent: ""))
        if let problem = e.availabilityProblem, e.state == .running {
            let item = NSMenuItem(title: problem, action: #selector(openSystemSettings), keyEquivalent: "")
            item.image = NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: nil)
            menu.addItem(item)
        }
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: L("Statistics…"), action: #selector(showStats), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: L("Settings…"), action: #selector(showSettingsGeneral), keyEquivalent: ","))
        menu.addItem(NSMenuItem(title: L("Diagnostics…"), action: #selector(showDiagnostics), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: L("Welcome Guide…"), action: #selector(showOnboarding), keyEquivalent: ""))
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: L("Quit Homeword"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        for item in menu.items where item.action != nil && item.action != #selector(NSApplication.terminate(_:)) { item.target = self }
    }

    @objc private func openSystemSettings() {
        NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/System Settings.app"))
    }

    @objc private func togglePredictions() {
        let next = !Pref.d.bool(forKey: Pref.predictions)
        Pref.d.set(next, forKey: Pref.predictions)
        predictor.clearSnooze()
        if !next { predictor.didDisable() }
        updateIcon()
    }
    @objc private func pause15Minutes() { predictor.snooze(for: 15 * 60) }
    @objc private func pause1Hour() { predictor.snooze(for: 60 * 60) }
    @objc private func resumeFromSnooze() { predictor.clearSnooze() }
    @objc private func chooseActiveAppStyle(_ sender: NSMenuItem) {
        guard let app = lastApp, let chosen = sender.representedObject as? String else { return }
        var choices = Style.userChoices
        if chosen == "auto" { choices.removeValue(forKey: app.bundle) } else { choices[app.bundle] = chosen }
        Style.userChoices = choices
        predictor.styleChanged(for: app.bundle, host: app.host)
    }
    @objc private func proofreadSelection() { DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { self.proofreader.run(mode: "fix") } }
    @objc private func rewriteSelection() { DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { self.proofreader.run(mode: "rewrite") } }
    @objc private func showActionsPalette() { DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { ActionsPalette.shared.open() } }
    @objc private func showDiagnostics() { DiagnosticsWindow.show() }
    @objc private func showOnboarding() { OnboardingWindow.show() }
    @objc private func openAccessibility() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }
    @objc private func openInputMonitoring() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent")!)
    }
    @objc private func startServices() { Services.shared.start(force: true) }
    @objc private func openKeyboardSettings() { InlinePrediction.openSettings() }
    @objc private func showSettingsGeneral() { showSettings(tab: "general") }
    @objc private func showStats() { showSettings(tab: "stats") }

    private func showSettings(tab: String) {
        nav.tab = tab
        let w = settings ?? {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 880, height: 660),
                             styleMask: [.titled, .closable, .miniaturizable, .resizable],
                             backing: .buffered, defer: false)
            w.minSize = NSSize(width: 820, height: 580)
            w.title = "Homeword"
            w.contentView = NSHostingView(rootView: SettingsView(nav: nav))
            w.isReleasedWhenClosed = false
            w.center()
            settings = w
            return w
        }()
        NSApp.activate()
        w.makeKeyAndOrderFront(nil)
    }
}
