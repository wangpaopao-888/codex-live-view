import AppKit
import LiveCore

final class ActivityToolButton: NSButton {
    private var hoverArea: NSTrackingArea?
    private let normalTint = Theme.muted

    init(symbol: String, description: String, target: AnyObject?, action: Selector?) {
        super.init(frame: .zero)
        self.target = target
        self.action = action
        image = NSImage(systemSymbolName: symbol, accessibilityDescription: description)?.withSymbolConfiguration(.init(pointSize: 11, weight: .medium))
        imagePosition = .imageOnly
        contentTintColor = normalTint
        title = ""
        toolTip = description
        setAccessibilityLabel(description)
        isBordered = false
        focusRingType = .none
        wantsLayer = true
        layer?.cornerRadius = 4
    }

    required init?(coder: NSCoder) { nil }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        if let hoverArea { removeTrackingArea(hoverArea) }
        let area = NSTrackingArea(rect: bounds, options: [.activeAlways, .mouseEnteredAndExited, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area)
        hoverArea = area
        super.updateTrackingAreas()
    }

    override func mouseEntered(with event: NSEvent) {
        layer?.backgroundColor = Theme.ink.withAlphaComponent(0.09).cgColor
        contentTintColor = Theme.ink
    }

    override func mouseExited(with event: NSEvent) {
        layer?.backgroundColor = NSColor.clear.cgColor
        contentTintColor = normalTint
    }

    func setSymbol(_ name: String, label: String) {
        image = NSImage(systemSymbolName: name, accessibilityDescription: label)?.withSymbolConfiguration(.init(pointSize: 11, weight: .medium))
        toolTip = label
        setAccessibilityLabel(label)
    }
}

extension Activity {
    var clipboardText: String {
        kind == .file || output.isEmpty ? body : body + "\n\n" + output
    }

    var diffSummary: String? {
        guard kind == .file, isDiff else { return nil }
        var added = 0, removed = 0
        for line in body.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("+") && !line.hasPrefix("+++ ") { added += 1 }
            if line.hasPrefix("-") && !line.hasPrefix("--- ") { removed += 1 }
        }
        return "+\(added)  −\(removed)"
    }
}

extension ActivityCompletion {
    var durationLabel: String? {
        guard let duration, duration.isFinite else { return nil }
        if duration < 60 { return String(format: "%.2fs", duration) }
        return String(format: "%dm %02ds", Int(duration) / 60, Int(duration) % 60)
    }

    var resultLabel: String {
        let status = switch outcome {
        case .completed: "DONE"
        case .failed: "FAILED"
        case .cancelled: "STOPPED"
        }
        if let code = activity.exitCode { return "\(status) · EXIT \(code)" }
        return status
    }

    var outcomeColor: NSColor {
        switch outcome {
        case .completed: Theme.file
        case .failed: Theme.deletion
        case .cancelled: Theme.warning
        }
    }
}
