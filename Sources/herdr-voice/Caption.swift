import AppKit

/// A caption bubble beside the orb with two lines: what the voice is doing (loading, listening, thinking, sending to an
/// agent, waiting for one) and what speech recognition heard from you, so a misheard command is seen before anything
/// acts on it. It floats with the orb, never takes focus or clicks, and goes away when there's nothing to show.
final class Caption {
    private let panel: NSPanel
    private let status: NSTextField
    private let heard: NSTextField
    private let box: NSVisualEffectView
    private var statusText: String?
    private var heardText: String?
    private var heardGeneration = 0
    private var anchor: NSRect = .zero
    private static let maxWidth: CGFloat = 340
    private static let padding = NSSize(width: 12, height: 8)
    private static let gap: CGFloat = 3

    init() {
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 10, height: 10),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = Orb.level
        panel.collectionBehavior = Orb.collectionBehavior
        panel.hidesOnDeactivate = false
        panel.ignoresMouseEvents = true

        box = NSVisualEffectView()
        box.material = .hudWindow
        box.blendingMode = .behindWindow
        box.state = .active
        box.wantsLayer = true
        box.layer?.cornerRadius = 10
        box.layer?.masksToBounds = true

        status = NSTextField(labelWithString: "")
        status.font = .systemFont(ofSize: 11, weight: .medium)
        status.textColor = .secondaryLabelColor
        status.lineBreakMode = .byTruncatingTail
        heard = NSTextField(wrappingLabelWithString: "")
        heard.font = .systemFont(ofSize: 13)
        heard.textColor = .labelColor
        heard.maximumNumberOfLines = 4
        heard.lineBreakMode = .byTruncatingTail
        heard.preferredMaxLayoutWidth = Caption.maxWidth - Caption.padding.width * 2
        box.addSubview(status)
        box.addSubview(heard)
        panel.contentView = box
        panel.alphaValue = 0
    }

    /// The top line; nil hides it. Cheap to call every frame: it only redraws on a change.
    func setStatus(_ text: String?) {
        guard text != statusText else { return }
        statusText = text
        layout()
    }

    /// What was heard; it fades after long enough to read.
    func showHeard(_ text: String) {
        heardText = text
        heardGeneration += 1
        let mine = heardGeneration
        layout()
        let seconds = min(4 + Double(text.split(separator: " ").count) * 0.25, 12)
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
            guard let self, self.heardGeneration == mine else { return }
            self.heardText = nil
            self.layout()
        }
    }

    /// The orb's window frame: the caption sits to its right, level with the sphere, flipped left near the edge.
    func follow(_ orb: NSRect) {
        anchor = orb
        place()
    }

    private func layout() {
        let inner = Caption.maxWidth - Caption.padding.width * 2
        var lines: [(NSTextField, NSSize)] = []
        status.isHidden = statusText == nil
        heard.isHidden = heardText == nil
        if let s = statusText {
            status.stringValue = s
            let fit = status.sizeThatFits(NSSize(width: inner, height: 20))
            lines.append((status, NSSize(width: min(ceil(fit.width), inner), height: ceil(fit.height))))
        }
        if let h = heardText {
            heard.stringValue = h
            let fit = heard.sizeThatFits(NSSize(width: inner, height: .greatestFiniteMagnitude))
            lines.append((heard, NSSize(width: ceil(fit.width), height: ceil(fit.height))))
        }
        guard !lines.isEmpty else {
            NSAnimationContext.runAnimationGroup { $0.duration = 0.3; panel.animator().alphaValue = 0 }
            return
        }
        let width = lines.map(\.1.width).max()! + Caption.padding.width * 2
        let height = lines.map(\.1.height).reduce(0, +) + Caption.gap * CGFloat(lines.count - 1) + Caption.padding.height * 2
        // Top to bottom: status above what was heard (AppKit's y grows upward).
        var y = height - Caption.padding.height
        for (field, size) in lines {
            y -= size.height
            field.frame = NSRect(x: Caption.padding.width, y: y, width: size.width, height: size.height)
            y -= Caption.gap
        }
        box.frame = NSRect(x: 0, y: 0, width: width, height: height)
        panel.setContentSize(NSSize(width: width, height: height))
        place()
        if !panel.isVisible { panel.orderFrontRegardless() }
        NSAnimationContext.runAnimationGroup { $0.duration = 0.12; panel.animator().alphaValue = 1 }
    }

    private func place() {
        let size = panel.frame.size
        var x = anchor.maxX - 6
        let screen = NSScreen.screens.first { $0.frame.intersects(anchor) } ?? NSScreen.main
        if let edge = screen?.visibleFrame.maxX, x + size.width > edge { x = anchor.minX - size.width + 6 }
        panel.setFrameOrigin(NSPoint(x: x, y: anchor.midY - size.height / 2))
    }
}
