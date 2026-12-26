// The pop-up that shows the suggestion next to the caret: a borderless panel that never takes focus or clicks. The next word
// (what Tab inserts) is highlighted, the rest dimmed.
import AppKit

final class SuggestionPanel {
    private let panel: NSPanel
    private let bg = NSVisualEffectView()
    private let label = NSTextField(labelWithString: "")
    private var leadingConstraint: NSLayoutConstraint!
    private var trailingConstraint: NSLayoutConstraint!
    private var hideToken = 0
    private(set) var visible = false

    init() {
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 200, height: 24), styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: true)
        panel.level = .popUpMenu
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        bg.material = .popover
        bg.state = .active
        bg.wantsLayer = true
        bg.layer?.cornerRadius = 6
        bg.layer?.masksToBounds = true
        label.lineBreakMode = .byTruncatingTail
        label.translatesAutoresizingMaskIntoConstraints = false
        bg.addSubview(label)
        leadingConstraint = label.leadingAnchor.constraint(equalTo: bg.leadingAnchor, constant: 8)
        trailingConstraint = label.trailingAnchor.constraint(equalTo: bg.trailingAnchor, constant: -8)
        NSLayoutConstraint.activate([
            leadingConstraint,
            trailingConstraint,
            label.centerYAnchor.constraint(equalTo: bg.centerYAnchor),
        ])
        panel.contentView = bg
    }

    private func metrics() -> (fontSize: CGFloat, hPad: CGFloat, vPad: CGFloat, maxWidth: CGFloat, radius: CGFloat) {
        let base = NSFont.systemFontSize
        switch Pref.d.string(forKey: Pref.popupSize) ?? "normal" {
        case "small": return (base - 1.5, 6, 6, 480, 5)
        case "large": return (base + 2.5, 10, 10, 600, 7)
        default: return (base, 8, 8, 520, 6)
        }
    }

    private func shortcutHint(hasRest: Bool) -> String {
        let wordKey = Pref.d.string(forKey: Pref.acceptKey) ?? "tab"
        let wordSym: String
        switch wordKey {
        case "right": wordSym = "→"
        case "optionTab": wordSym = "⌥⇥"
        default: wordSym = "⇥"
        }
        guard hasRest else { return "   " + wordSym }
        let allKey = Pref.d.string(forKey: Pref.acceptAllKey) ?? "right"
        if allKey != "off" && allKey != wordKey {
            let allSym: String? = allKey == "right" ? "→" : (allKey == "shiftTab" ? "⇧⇥" : nil)
            if let allSym { return "   " + wordSym + " · " + allSym }
        }
        return "   " + wordSym
    }

    /// `word`: the next word as it will read after Tab (the unfinished word completed); `rest`: the words after it.
    func show(word: String, rest: String, caret: CGRect?, field: CGRect?, beside: Bool) {
        hideToken += 1
        let m = metrics()
        leadingConstraint.constant = m.hPad
        trailingConstraint.constant = -m.hPad
        bg.layer?.cornerRadius = m.radius

        let s = NSMutableAttributedString(string: word, attributes: [.font: NSFont.systemFont(ofSize: m.fontSize, weight: .semibold),
                                                                     .foregroundColor: NSColor.controlAccentColor])
        if !rest.isEmpty {
            s.append(NSAttributedString(string: " " + rest, attributes: [.font: NSFont.systemFont(ofSize: m.fontSize),
                                                                         .foregroundColor: NSColor.secondaryLabelColor]))
        }
        s.append(NSAttributedString(string: shortcutHint(hasRest: !rest.isEmpty),
                                    attributes: [.font: NSFont.systemFont(ofSize: max(9, m.fontSize - 2)),
                                                 .foregroundColor: NSColor.tertiaryLabelColor]))
        label.attributedStringValue = s
        let w = min(ceil(s.size().width) + m.hPad * 2 + 2, m.maxWidth), h = ceil(s.size().height) + m.vPad
        // anchor: the caret, else the bottom left of the text field
        let anchor = AX.toCocoa(caret ?? field.map { CGRect(x: $0.minX + 4, y: $0.maxY - 20, width: 1, height: 18) } ?? .zero)
        var origin = beside ? CGPoint(x: anchor.maxX + 6, y: anchor.midY - h / 2) : CGPoint(x: anchor.minX - 8, y: anchor.minY - h - 4)
        let screen = NSScreen.screens.first(where: { $0.frame.contains(anchor.origin) }) ?? NSScreen.main
        if let vf = screen?.visibleFrame {
            if origin.y < vf.minY { origin.y = anchor.maxY + 4 }          // no room below: above the caret
            origin.x = min(max(origin.x, vf.minX + 4), vf.maxX - w - 4)
        }
        let wasVisible = visible
        panel.setFrame(NSRect(x: origin.x, y: origin.y, width: w, height: h), display: true)
        visible = true
        if !wasVisible {
            if !panel.isVisible { panel.alphaValue = 0 }
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.08
                panel.animator().alphaValue = 1
            }
        } else {
            panel.alphaValue = 1
            panel.orderFrontRegardless()
        }
    }

    func hide() {
        guard visible else { return }
        visible = false
        hideToken += 1
        let token = hideToken
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.06
            panel.animator().alphaValue = 0
        }) { [weak self] in
            guard let self, self.hideToken == token, !self.visible else { return }
            self.panel.orderOut(nil)
            self.panel.alphaValue = 1
        }
    }
}
