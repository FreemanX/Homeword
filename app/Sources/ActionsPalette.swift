// Quick Writing Actions Palette: a compact floating command palette near the selection or mouse cursor for picking any
// proofreading or writing transformation mode with 1–5, arrow keys + Return, or a click.
import AppKit
import Carbon.HIToolbox
import SwiftUI

extension Hotkey {
    static let defaultActionsPalette = Hotkey(code: kVK_Space, mods: CGEventFlags([.maskControl, .maskAlternate]).rawValue)
}

struct WritingAction: Identifiable {
    let id: String
    let title: String
    let subtitle: String
    let icon: String
    let key: String
}

final class ActionsPaletteModel: ObservableObject {
    @Published var selected = 0
    @Published var hovered: Int? = nil

    let actions: [WritingAction] = [
        WritingAction(id: "fix", title: L("Proofread"), subtitle: L("Fix spelling & grammar"), icon: "checkmark.circle", key: "1"),
        WritingAction(id: "rewrite", title: L("Rewrite"), subtitle: L("Clearer, same meaning"), icon: "arrow.triangle.2.circlepath", key: "2"),
        WritingAction(id: "concise", title: L("Shorter"), subtitle: L("Tighten wording"), icon: "arrow.down.right.and.arrow.up.left", key: "3"),
        WritingAction(id: "formal", title: L("More Formal"), subtitle: L("Professional tone"), icon: "briefcase", key: "4"),
        WritingAction(id: "friendly", title: L("Friendly"), subtitle: L("Warm & natural"), icon: "face.smiling", key: "5"),
    ]
}

private struct ActionsPaletteView: View {
    @ObservedObject var model: ActionsPaletteModel
    var onPick: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(L("Writing Actions"))
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
                .padding(.top, 4)

            VStack(spacing: 2) {
                ForEach(Array(model.actions.enumerated()), id: \.element.id) { idx, action in
                    let active = model.selected == idx || model.hovered == idx
                    Button(action: { onPick(action.id) }) {
                        HStack(spacing: 10) {
                            Image(systemName: action.icon)
                                .frame(width: 18)
                                .foregroundStyle(active ? Color.accentColor : Color.secondary)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(action.title)
                                    .font(.body.weight(.medium))
                                    .foregroundStyle(.primary)
                                Text(action.subtitle)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(action.key)
                                .font(.caption.monospacedDigit().weight(.medium))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(RoundedRectangle(cornerRadius: 4).fill(Color.secondary.opacity(0.14)))
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                        .background(
                            RoundedRectangle(cornerRadius: 6)
                                .fill(active ? Color.accentColor.opacity(0.14) : Color.clear)
                        )
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .onHover { over in
                        model.hovered = over ? idx : (model.hovered == idx ? nil : model.hovered)
                        if over { model.selected = idx }
                    }
                }
            }

            Divider().padding(.vertical, 2)

            Text(L("1–5 or ↑↓ Return · Esc to close"))
                .font(.caption2)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
                .padding(.bottom, 2)
        }
        .padding(8)
        .frame(width: 280)
        .background(Color(nsColor: .windowBackgroundColor))
    }
}

final class ActionsPalette: NSObject, NSWindowDelegate {
    static let shared = ActionsPalette()

    var proofreader: Proofreader?
    private let panel: KeyPanel
    private let model = ActionsPaletteModel()
    private var onPick: ((String) -> Void)?
    private var keyMonitor: Any?

    override init() {
        panel = KeyPanel(contentRect: NSRect(x: 0, y: 0, width: 280, height: 240),
                         styleMask: [.titled, .nonactivatingPanel, .fullSizeContentView],
                         backing: .buffered, defer: true)
        super.init()
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isMovableByWindowBackground = true
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.delegate = self
        for b in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            panel.standardWindowButton(b)?.isHidden = true
        }
        let host = NSHostingView(rootView: ActionsPaletteView(model: model, onPick: { [weak self] mode in
            self?.choose(mode)
        }))
        host.safeAreaRegions = []
        panel.contentView = host
    }

    convenience init(proofreader: Proofreader) {
        self.init()
        self.proofreader = proofreader
    }

    /// Open the palette and run the chosen mode on `proofreader`.
    func open() {
        show { [weak self] mode in
            self?.proofreader?.run(mode: mode)
        }
    }

    /// Show the palette near the current selection (or mouse cursor) and call `onPick` with the chosen mode.
    func show(onPick: @escaping (String) -> Void) {
        if panel.isVisible { close() }
        self.onPick = onPick
        model.selected = 0
        model.hovered = nil
        DispatchQueue.global(qos: .userInitiated).async {
            let rect = SelectionSnapshot.read()?.rect
            DispatchQueue.main.async {
                self.place(near: rect)
                self.installKeyMonitor()
            }
        }
    }

    /// For development (`-demoPalette 1`): open the palette at the mouse cursor without a target selection.
    func demo() {
        if panel.isVisible { close() }
        self.onPick = { [weak self] mode in
            self?.proofreader?.run(mode: mode)
        }
        model.selected = 0
        model.hovered = nil
        NSApp.activate()
        place(near: nil)
        installKeyMonitor()
    }

    func close() {
        removeKeyMonitor()
        onPick = nil
        panel.orderOut(nil)
    }

    func windowDidResignKey(_ notification: Notification) {
        if panel.isVisible { close() }
    }

    private func choose(_ mode: String) {
        let handler = onPick
        close()
        handler?(mode)
    }

    private func installKeyMonitor() {
        removeKeyMonitor()
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.panel.isVisible else { return event }
            let code = Int(event.keyCode)
            let count = self.model.actions.count
            switch code {
            case kVK_Escape:
                self.close()
                return nil
            case kVK_UpArrow:
                self.model.selected = (self.model.selected - 1 + count) % count
                self.model.hovered = nil
                return nil
            case kVK_DownArrow:
                self.model.selected = (self.model.selected + 1) % count
                self.model.hovered = nil
                return nil
            case kVK_Return, kVK_ANSI_KeypadEnter:
                let mode = self.model.actions[self.model.selected].id
                self.choose(mode)
                return nil
            case kVK_ANSI_1: self.choose(self.model.actions[0].id); return nil
            case kVK_ANSI_2: self.choose(self.model.actions[1].id); return nil
            case kVK_ANSI_3: self.choose(self.model.actions[2].id); return nil
            case kVK_ANSI_4: self.choose(self.model.actions[3].id); return nil
            case kVK_ANSI_5: self.choose(self.model.actions[4].id); return nil
            default:
                return event
            }
        }
    }

    private func removeKeyMonitor() {
        if let m = keyMonitor { NSEvent.removeMonitor(m) }
        keyMonitor = nil
    }

    private func place(near rect: CGRect?) {
        if let v = panel.contentView {
            let size = v.fittingSize
            panel.setFrame(NSRect(origin: panel.frame.origin, size: size), display: true)
        }
        let size = panel.frame.size
        var origin: CGPoint
        if let rect {
            let r = AX.toCocoa(rect)
            origin = CGPoint(x: r.minX, y: r.minY - size.height - 8)
        } else {
            let m = NSEvent.mouseLocation
            origin = CGPoint(x: m.x - size.width / 2, y: m.y - size.height - 12)
        }
        if let vf = (NSScreen.screens.first { $0.frame.contains(origin) } ?? NSScreen.main)?.visibleFrame {
            if origin.y < vf.minY, let rect { origin.y = AX.toCocoa(rect).maxY + 8 }
            origin.x = min(max(origin.x, vf.minX + 8), vf.maxX - size.width - 8)
            origin.y = min(max(origin.y, vf.minY + 8), vf.maxY - size.height - 8)
        }
        panel.setFrame(NSRect(origin: origin, size: size), display: true)
        panel.makeKeyAndOrderFront(nil)
    }
}
