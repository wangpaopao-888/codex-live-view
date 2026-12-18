import AppKit

final class CodeTextView: NSTextView {
    var showsTypingCaret = false { didSet { needsDisplay = true } }
    var caretColor = Theme.file
    private(set) var lineStarts = [0]
    var highlightsEditing = false
    var isDiff = false
    private var lastPulseLine: Int?
    private var pulse: (lineStart: Int, color: NSColor, started: TimeInterval)?
    var hasActivePulse: Bool { pulse != nil }

    func trimLineStarts(to length: Int) {
        lineStarts.removeAll { $0 > length }
        if let lastPulseLine, lastPulseLine >= length { self.lastPulseLine = nil; pulse = nil }
    }

    func appendLineStarts(from source: NSString, range: NSRange) {
        for index in range.location..<NSMaxRange(range) where source.character(at: index) == 10 {
            lineStarts.append(index + 1)
        }
    }

    func noteReveal(at time: TimeInterval) {
        guard highlightsEditing, isDiff, !string.isEmpty else { return }
        let source = string as NSString
        let index = max(0, source.length - 1)
        guard let start = lineStarts.last(where: { $0 <= index }), start < source.length, start != lastPulseLine else { return }
        let marker = source.character(at: start)
        guard marker == 43 || marker == 45 else { return }
        lastPulseLine = start
        pulse = (start, marker == 43 ? Theme.file : Theme.deletion, time)
        needsDisplay = true
    }

    func advancePulse(at time: TimeInterval) {
        guard let pulse else { return }
        if time - pulse.started >= 0.2 { self.pulse = nil }
        needsDisplay = true
    }

    private func rowRect(at character: Int) -> CGRect? {
        guard let manager = layoutManager, manager.numberOfGlyphs > 0,
              character >= 0, character < (string as NSString).length else { return nil }
        let index = manager.glyphIndexForCharacter(at: character)
        let fragment = manager.lineFragmentRect(forGlyphAt: index, effectiveRange: nil)
        let origin = textContainerOrigin
        return CGRect(x: visibleRect.minX, y: fragment.minY + origin.y, width: visibleRect.width, height: fragment.height)
    }

    override func draw(_ dirtyRect: NSRect) {
        if highlightsEditing {
            let length = (string as NSString).length
            if showsTypingCaret, length > 0, let line = rowRect(at: length - 1) {
                caretColor.withAlphaComponent(0.055).setFill()
                line.intersection(dirtyRect).fill()
            }
            if let pulse, let line = rowRect(at: pulse.lineStart) {
                let age = ProcessInfo.processInfo.systemUptime - pulse.started
                let alpha = 0.23 * max(0, 1 - age / 0.2)
                pulse.color.withAlphaComponent(alpha).setFill()
                line.intersection(dirtyRect).fill()
            }
        }
        super.draw(dirtyRect)
        guard showsTypingCaret, let manager = layoutManager, let container = textContainer else { return }
        let origin = textContainerOrigin
        let source = string as NSString
        var rect = CGRect(x: origin.x, y: origin.y, width: 2, height: 15)
        if source.length > 0, manager.numberOfGlyphs > 0 {
            if source.hasSuffix("\n"), !manager.extraLineFragmentRect.isEmpty {
                let fragment = manager.extraLineFragmentUsedRect
                rect.origin = CGPoint(x: origin.x + fragment.minX, y: origin.y + fragment.minY)
                rect.size.height = max(15, fragment.height)
            } else {
                let glyph = manager.glyphIndexForCharacter(at: source.length - 1)
                let glyphRect = manager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container)
                rect.origin = CGPoint(x: origin.x + glyphRect.maxX, y: origin.y + glyphRect.minY + 1)
                rect.size.height = max(14, glyphRect.height - 2)
            }
        }
        caretColor.setFill()
        NSBezierPath(roundedRect: rect, xRadius: 1, yRadius: 1).fill()
    }
}

final class CodeGutter: NSRulerView {
    weak var editor: CodeTextView?
    override var isFlipped: Bool { true }

    init(scroll: NSScrollView, editor: CodeTextView) {
        self.editor = editor
        super.init(scrollView: scroll, orientation: .verticalRuler)
        ruleThickness = 40
        clientView = editor
    }

    required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func draw(_ dirtyRect: NSRect) {
        Theme.canvas.setFill()
        dirtyRect.fill()
        Theme.border.setFill()
        CGRect(x: bounds.maxX - 1, y: dirtyRect.minY, width: 1, height: dirtyRect.height).fill()
        guard let editor, let manager = editor.layoutManager, let container = editor.textContainer else { return }
        let origin = editor.textContainerOrigin
        let visible = editor.visibleRect.offsetBy(dx: -origin.x, dy: -origin.y)
        let range = manager.glyphRange(forBoundingRect: visible, in: container)
        let source = editor.string as NSString
        let starts = editor.lineStarts
        let font = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .regular)
        var lastNumber = 0
        func drawNumber(_ line: Int, at y: CGFloat) {
            let value = "\(line)" as NSString
            let isCurrent = editor.showsTypingCaret && line == starts.count
            let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: isCurrent ? Theme.muted : Theme.quiet]
            let size = value.size(withAttributes: attributes)
            value.draw(at: CGPoint(x: bounds.maxX - 9 - size.width, y: y + 1), withAttributes: attributes)
        }
        manager.enumerateLineFragments(forGlyphRange: range) { _, used, _, glyphs, _ in
            let charIndex = manager.characterIndexForGlyph(at: glyphs.location)
            var low = 0, high = starts.count
            while low < high {
                let middle = (low + high) / 2
                if starts[middle] <= charIndex { low = middle + 1 } else { high = middle }
            }
            guard low != lastNumber else { return }
            lastNumber = low
            let point = editor.convert(CGPoint(x: 0, y: used.minY + origin.y), to: self)
            drawNumber(low, at: point.y)
        }
        if source.length == 0 || (source.hasSuffix("\n") && !manager.extraLineFragmentRect.isEmpty) {
            let point = editor.convert(CGPoint(x: 0, y: manager.extraLineFragmentUsedRect.minY + origin.y), to: self)
            drawNumber(starts.count, at: point.y)
        }
    }
}
