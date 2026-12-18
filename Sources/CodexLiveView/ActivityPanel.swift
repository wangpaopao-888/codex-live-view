import AppKit
import LiveCore

final class ActivityPanel: NSPanel {
    static let entranceDuration: TimeInterval = 0.2
    static let exitDuration: TimeInterval = 0.2
    static let completionHold: TimeInterval = 0.8
    private var card: ActivityCard
    private(set) var activity: Activity
    private(set) var isFinishing = false
    private(set) var isDismissing = false
    private(set) var hasEntered = false
    private var shownAt: TimeInterval = 0
    private var closeWork: DispatchWorkItem?
    private var closeGeneration = 0
    private var completionCallback: (() -> Void)?
    private(set) var layoutFrame: CGRect?
    private(set) var completion: ActivityCompletion?
    var onExpand: (() -> Void)?
    var onDetail: (() -> Void)?
    var expanded = false { didSet { card.setExpanded(expanded) } }

    init(activity: Activity) {
        self.activity = activity
        self.card = ActivityCard(activity: activity)
        super.init(contentRect: NSRect(origin: .zero, size: PanelLayout.size(for: activity)),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        title = activity.context.windowName
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isMovable = false
        acceptsMouseMovedEvents = true
        hidesOnDeactivate = false
        isFloatingPanel = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        let container = NSView(frame: NSRect(origin: .zero, size: frame.size))
        container.wantsLayer = true
        card.frame = container.bounds
        card.autoresizingMask = [.width, .height]
        container.addSubview(card)
        contentView = container
        sharingType = .readOnly
        appearance = NSAppearance(named: .darkAqua)
        animationBehavior = .none
        isReleasedWhenClosed = false
        configureCard()
    }

    private func configureCard() {
        card.onExpand = { [weak self] in self?.onExpand?() }
        card.onDetail = { [weak self] in self?.onDetail?() }
        card.setExpanded(expanded)
    }

    /// Keep the native window and its grid position; only its read-only activity content changes.
    func present(_ new: Activity, completion newCompletion: ActivityCompletion?, turnEnded: Bool) {
        if activity.id != new.id || (isDismissing && !turnEnded) {
            closeWork?.cancel()
            closeWork = nil
            closeGeneration += 1
            completionCallback = nil
            isFinishing = false
            isDismissing = false
            completion = nil
            let old = card
            let replacement = ActivityCard(activity: new)
            card = replacement
            activity = new
            title = new.context.windowName
            if let container = contentView {
                replacement.frame = container.bounds
                replacement.autoresizingMask = [.width, .height]
                container.addSubview(replacement, positioned: .above, relativeTo: old)
                if isVisible && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                    replacement.alphaValue = 0
                    NSAnimationContext.runAnimationGroup { context in
                        context.duration = 0.12
                        context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                        old.animator().alphaValue = 0
                        replacement.animator().alphaValue = 1
                    } completionHandler: { old.removeFromSuperview() }
                } else { old.removeFromSuperview() }
            }
            configureCard()
        } else { update(new) }
        if let newCompletion {
            let existing = completion
            completion = newCompletion
            if existing?.activity.id != newCompletion.activity.id || existing?.finishedAt != newCompletion.finishedAt {
                card.markComplete(newCompletion, revealBy: ProcessInfo.processInfo.systemUptime + 0.65)
            }
        }
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .mouseMoved, .mouseEntered, .mouseExited, .leftMouseDown, .rightMouseDown:
            card.setHover(card.bounds.contains(card.convert(event.locationInWindow, from: nil)))
        default: break
        }
        super.sendEvent(event)
    }

    var needsReveal: Bool { card.needsReveal }

    func advance(at time: TimeInterval) { card.advance(at: time) }

    func update(_ new: Activity) {
        guard activity != new else { return }
        activity = new
        title = new.context.windowName
        card.update(new)
    }

    func show(at frame: CGRect) {
        layoutFrame = frame
        setFrame(frame, display: true)
        shownAt = ProcessInfo.processInfo.systemUptime
        hasEntered = true
        card.prepareAppearance()
        orderFrontRegardless()
        card.animateVisibility(appearing: true, duration: Self.entranceDuration)
    }

    func animateLayout(to frame: CGRect) {
        guard layoutFrame != frame else { return }
        layoutFrame = frame
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            setFrame(frame, display: true)
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.18
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            animator().setFrame(frame, display: true)
        }
    }

    /// All retained panels leave together only when their conversation turn ends.
    func finishTurn(onClose: @escaping () -> Void) {
        guard !isFinishing else { return }
        isFinishing = true
        completionCallback = onClose
        let now = ProcessInfo.processInfo.systemUptime
        if completion == nil { card.markTurnEnded() }
        let holdUntil = max(now, shownAt + Self.entranceDuration) + Self.completionHold
        let work = DispatchWorkItem { [weak self] in self?.dismiss() }
        closeWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0, holdUntil - now), execute: work)
    }

    func dismiss(onClose: (() -> Void)? = nil) {
        guard !isDismissing else { return }
        isDismissing = true
        closeGeneration += 1
        let generation = closeGeneration
        if let onClose { completionCallback = onClose }
        closeWork?.cancel()
        closeWork = nil
        isFinishing = true
        card.advance(at: ProcessInfo.processInfo.systemUptime + 10)
        card.animateVisibility(appearing: false, duration: Self.exitDuration)
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.exitDuration) { [weak self] in
            guard let self, self.closeGeneration == generation else { return }
            self.close()
            self.completionCallback?()
            self.completionCallback = nil
        }
    }

    func closeImmediately() {
        closeGeneration += 1
        closeWork?.cancel()
        completionCallback = nil
        close()
    }
}

final class ActivityCard: NSView {
    private let accent: NSColor
    private let terminal: TerminalAppearance?
    private let header: NSView
    private let accentBar: NSView
    private let glyph = NSImageView()
    private let state = label("● 编辑中", size: 10, weight: .semibold, color: Theme.file)
    private let windowName = label(size: 12.5, weight: .semibold)
    private let title = label(size: 10.5, weight: .medium, color: Theme.muted)
    private let scroll = NSScrollView()
    private let text = CodeTextView()
    private var gutter: CodeGutter?
    private let footer: NSView
    private let source = label("CODEX  /  LOCAL", size: 9, weight: .medium, color: Theme.quiet, mono: true)
    private let summary = label(size: 9, weight: .medium, color: Theme.muted, mono: true)
    private let contextDot = layerView(color: Theme.quiet, radius: 3)
    private let hoverControls = layerView(color: Theme.header, radius: 5)
    private var expandButton: ActivityToolButton!
    private var copyButton: ActivityToolButton!
    private var detailButton: ActivityToolButton!
    private var hoverArea: NSTrackingArea?
    private var hovering = false
    private var currentActivity: Activity
    var onExpand: (() -> Void)?
    var onDetail: (() -> Void)?
    private let line: NSView
    private var cachedBody = ""
    private var cachedOutput = ""
    private let isFile: Bool
    private var target = NSAttributedString(string: "")
    private var reveal: RevealPlan?
    private var revealed = 0
    private var preferredTextWidth: CGFloat = 0
    private var completion: ActivityCompletion?
    var needsReveal: Bool { revealed < target.length || text.hasActivePulse }

    init(activity: Activity) {
        currentActivity = activity
        isFile = activity.kind == .file
        terminal = isFile ? nil : TerminalAppearance(command: activity.body)
        accent = terminal?.accent ?? Theme.file
        header = layerView(color: terminal == nil ? Theme.header : TerminalAppearance.header)
        footer = layerView(color: terminal == nil ? Theme.canvas : TerminalAppearance.footer)
        line = layerView(color: terminal == nil ? Theme.border : TerminalAppearance.border)
        accentBar = layerView(color: accent, radius: 1)
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = (isFile ? Theme.panel : TerminalAppearance.canvas).cgColor
        layer?.cornerRadius = isFile ? 14 : 9
        layer?.borderColor = (isFile ? Theme.border : TerminalAppearance.border).cgColor
        layer?.borderWidth = 1
        layer?.masksToBounds = true
        glyph.image = NSImage(systemSymbolName: terminal?.symbol ?? "chevron.left.forwardslash.chevron.right", accessibilityDescription: nil)
        glyph.contentTintColor = accent
        glyph.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 11, weight: .medium)
        windowName.lineBreakMode = .byTruncatingTail
        title.lineBreakMode = .byTruncatingTail
        if !isFile {
            windowName.textColor = TerminalAppearance.ink
            title.textColor = TerminalAppearance.muted
            source.stringValue = "SHELL  /  LOCAL"
            source.textColor = TerminalAppearance.quiet
            summary.textColor = TerminalAppearance.muted
            state.stringValue = "● 运行中"
            state.textColor = accent
        }
        for view in [header, scroll, footer, line] { addSubview(view) }
        for view in [accentBar, glyph, windowName, title, state] { header.addSubview(view) }
        footer.addSubview(contextDot)
        footer.addSubview(source)
        footer.addSubview(summary)
        hoverControls.layer?.backgroundColor = (isFile ? Theme.canvas : TerminalAppearance.footer).cgColor
        hoverControls.isHidden = true
        hoverControls.alphaValue = 0
        expandButton = ActivityToolButton(symbol: "arrow.up.left.and.arrow.down.right", description: "放大窗口", target: self, action: #selector(expandAction))
        copyButton = ActivityToolButton(symbol: "doc.on.doc", description: "复制内容", target: self, action: #selector(copyAction))
        detailButton = ActivityToolButton(symbol: "info.circle", description: "查看详情", target: self, action: #selector(detailAction))
        for button in [expandButton!, copyButton!, detailButton!] { hoverControls.addSubview(button) }
        footer.addSubview(hoverControls)
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        scroll.scrollerStyle = .overlay
        text.isEditable = false
        text.isSelectable = true
        text.drawsBackground = false
        text.font = CodeSyntax.font
        text.caretColor = accent
        text.highlightsEditing = isFile
        text.isDiff = activity.isDiff
        text.textContainerInset = NSSize(width: isFile ? 9 : 12, height: 9)
        text.textContainer?.lineFragmentPadding = 0
        text.textContainer?.widthTracksTextView = !isFile
        text.layoutManager?.allowsNonContiguousLayout = true
        text.isVerticallyResizable = true
        text.isHorizontallyResizable = isFile
        text.autoresizingMask = isFile ? [] : [.width]
        text.minSize = NSSize(width: 0, height: 0)
        text.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        text.textColor = isFile ? Theme.ink : TerminalAppearance.ink
        scroll.documentView = text
        if isFile {
            scroll.hasHorizontalScroller = true
            scroll.hasVerticalRuler = true
            let ruler = CodeGutter(scroll: scroll, editor: text)
            scroll.verticalRulerView = ruler
            scroll.rulersVisible = true
            gutter = ruler
            text.textContainer?.containerSize = NSSize(width: 100_000, height: CGFloat.greatestFiniteMagnitude)
        }
        update(activity)
    }

    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        let w = bounds.width, h = bounds.height
        let compact = h < 205 || w < 320
        let headerHeight: CGFloat = 28
        let footerHeight: CGFloat = compact ? 19 : 25
        header.frame = CGRect(x: 1, y: h - headerHeight, width: w - 2, height: headerHeight - 1)
        accentBar.frame = isFile ? CGRect(x: 7, y: 7, width: 2, height: 13) : CGRect(x: 0, y: 0, width: 3, height: headerHeight - 1)
        glyph.frame = CGRect(x: isFile ? 13 : 9, y: 6, width: 15, height: 15)
        let stateFont = state.font ?? .systemFont(ofSize: 10, weight: .semibold)
        let stateWidth = ceil((state.stringValue as NSString).size(withAttributes: [.font: stateFont]).width) + 7
        state.frame = CGRect(x: max(30, w - stateWidth - 8), y: 6, width: stateWidth, height: 15)
        state.alignment = .right
        let textX: CGFloat = isFile ? 33 : 29
        let textEnd = state.frame.minX - 5
        let available = max(0, textEnd - textX)
        let nameFont = windowName.font ?? .systemFont(ofSize: 12.5, weight: .semibold)
        let measuredWidth = (windowName.stringValue as NSString).size(withAttributes: [.font: nameFont]).width
        let nameWidth = min(available, ceil(measuredWidth) + 10)
        windowName.frame = CGRect(x: textX, y: 5, width: nameWidth, height: 17)
        let titleX = textX + nameWidth + 4
        let titleWidth = max(0, textEnd - titleX)
        title.frame = CGRect(x: titleX, y: 6, width: titleWidth, height: 15)
        title.isHidden = titleWidth < 24
        line.frame = CGRect(x: 1, y: h - headerHeight - 1, width: w - 2, height: 1)
        footer.frame = CGRect(x: 1, y: 1, width: w - 2, height: footerHeight)
        let footerY = max(1, (footerHeight - 12) / 2)
        contextDot.frame = CGRect(x: 12, y: footerY + 3, width: 6, height: 6)
        let summaryWidth = min(147, w / 2)
        let summaryX = max(8, w - summaryWidth - 12)
        hoverControls.frame = CGRect(x: max(6, w - 81), y: max(0, (footerHeight - 19) / 2), width: 75, height: 19)
        let sourceEnd = hovering ? hoverControls.frame.minX : summaryX
        source.frame = CGRect(x: 23, y: footerY, width: max(0, sourceEnd - 30), height: 12)
        summary.frame = CGRect(x: summaryX, y: footerY, width: summaryWidth, height: 12)
        summary.alignment = .right
        contextDot.isHidden = w < 190
        source.isHidden = w < 190
        for (index, button) in [expandButton!, copyButton!, detailButton!].enumerated() {
            button.frame = CGRect(x: 2 + index * 24, y: 1, width: 22, height: 17)
        }
        scroll.frame = CGRect(x: 1, y: footerHeight + 1, width: max(1, w - 2), height: max(1, h - headerHeight - footerHeight - 2))
        let inset = NSSize(width: isFile ? 9 : 12, height: compact ? 5 : 9)
        if text.textContainerInset != inset { text.textContainerInset = inset }
        let contentWidth = max(1, scroll.contentSize.width)
        if isFile {
            text.minSize = NSSize(width: contentWidth, height: 0)
            text.frame.size.width = max(contentWidth, preferredTextWidth)
        } else {
            text.frame.size.width = contentWidth
            text.textContainer?.containerSize = NSSize(width: contentWidth, height: CGFloat.greatestFiniteMagnitude)
        }
        gutter?.needsDisplay = true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea { removeTrackingArea(hoverArea) }
        let area = NSTrackingArea(rect: bounds, options: [.activeAlways, .mouseEnteredAndExited, .mouseMoved, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area)
        hoverArea = area
    }

    override func mouseEntered(with event: NSEvent) { setHover(true) }
    override func mouseMoved(with event: NSEvent) { setHover(true) }
    override func mouseExited(with event: NSEvent) { setHover(false) }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {
        setHover(true)
        super.mouseDown(with: event)
    }

    func setHover(_ value: Bool) {
        guard hovering != value else { return }
        hovering = value
        summary.isHidden = value
        if value { hoverControls.isHidden = false }
        needsLayout = true
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.12
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            hoverControls.animator().alphaValue = value ? 1 : 0
        } completionHandler: { [weak self] in
            if let self, !self.hovering { self.hoverControls.isHidden = true }
        }
    }

    func setExpanded(_ expanded: Bool) {
        expandButton.setSymbol(expanded ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right", label: expanded ? "恢复自动大小" : "放大窗口")
    }

    @objc private func expandAction() { onExpand?() }
    @objc private func detailAction() { onDetail?() }
    @objc private func copyAction() {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(currentActivity.clipboardText, forType: .string)
        copyButton.setSymbol("checkmark", label: "已复制")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.65) { [weak self] in self?.copyButton.setSymbol("doc.on.doc", label: "复制内容") }
    }

    func update(_ activity: Activity) {
        currentActivity = activity
        text.isDiff = activity.isDiff
        windowName.stringValue = activity.context.compactWindowName
        title.stringValue = "· " + activity.typeLabel
        if completion == nil {
            state.stringValue = "● " + activity.statusLabel()
            state.textColor = activity.awaitingFeedback ? Theme.warning : accent
        }
        updateHeaderTooltip()
        needsLayout = true
        let lines = activity.body.split(separator: "\n", omittingEmptySubsequences: false).count
        source.stringValue = activity.context.label
        source.toolTip = "\(activity.context.workingDirectory) · \(activity.context.threadID)"
        let identity = Theme.identityColor(activity.context)
        contextDot.layer?.backgroundColor = identity.cgColor
        source.textColor = identity
        summary.stringValue = activity.kind == .file ? (activity.diffSummary ?? "\(lines) LINES") : (activity.output.isEmpty ? "EXECUTING" : "OUTPUT LIVE")
        if let completion { showCompletionSummary(completion) }
        guard cachedBody != activity.body || cachedOutput != activity.output || target.length == 0 else { return }
        cachedBody = activity.body
        cachedOutput = activity.output
        let newTarget = CodeSyntax.render(activity, terminal: terminal)
        let existing = text.string as NSString
        let kept = RevealPlan.commonPrefix(existing, newTarget.string as NSString)
        if let storage = text.textStorage, storage.length > kept {
            storage.deleteCharacters(in: NSRange(location: kept, length: storage.length - kept))
        }
        text.trimLineStarts(to: kept)
        target = newTarget
        revealed = kept
        if isFile {
            let columns = activity.body.split(separator: "\n", omittingEmptySubsequences: false)
                .map { $0.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) } }.max() ?? 0
            preferredTextWidth = min(12_000, CGFloat(columns) * 7.4 + 24)
            needsLayout = true
        }
        let now = ProcessInfo.processInfo.systemUptime
        reveal = RevealPlan(from: revealed, to: target.length, start: now)
        text.showsTypingCaret = revealed < target.length
        gutter?.needsDisplay = true
    }

    private func updateHeaderTooltip() {
        let category = terminal.map { "TERMINAL / " + $0.category } ?? "FILE CHANGE"
        let operation = isFile ? currentActivity.title : currentActivity.body
        let location = currentActivity.detail.isEmpty ? "shell  ·  local execution" : currentActivity.detail
        let tooltip = [currentActivity.context.windowName, category + "  ·  " + state.stringValue, operation, location].joined(separator: "\n")
        for view in [header, glyph, windowName, title, state] { view.toolTip = tooltip }
    }

    func advance(at time: TimeInterval) {
        text.advancePulse(at: time)
        guard revealed < target.length, let reveal, let storage = text.textStorage else { return }
        let next = RevealPlan.safeBoundary(in: target.string as NSString, at: reveal.position(at: time))
        guard next > revealed else { return }
        let range = NSRange(location: revealed, length: next - revealed)
        storage.append(target.attributedSubstring(from: range))
        text.appendLineStarts(from: target.string as NSString, range: range)
        revealed = next
        text.showsTypingCaret = revealed < target.length
        text.noteReveal(at: time)
        text.scrollRangeToVisible(NSRange(location: revealed, length: 0))
        gutter?.needsDisplay = true
        if revealed >= target.length {
            self.reveal = nil
            if isFile, let manager = text.layoutManager, let container = text.textContainer {
                let contentHeight = manager.usedRect(for: container).height + text.textContainerInset.height * 2
                if contentHeight <= scroll.contentSize.height { text.scrollToBeginningOfDocument(nil) }
            }
            if let completion { showCompletionSummary(completion) }
        }
    }

    func markTurnEnded() {
        state.stringValue = "● 已结束"
        state.textColor = Theme.muted
        summary.stringValue = "TURN COMPLETE"
        updateHeaderTooltip()
        needsLayout = true
    }

    func markComplete(_ completion: ActivityCompletion, revealBy deadline: TimeInterval) {
        self.completion = completion
        state.stringValue = "● " + currentActivity.statusLabel(outcome: completion.outcome)
        switch completion.outcome {
        case .completed:
            state.textColor = Theme.file
        case .failed:
            state.textColor = Theme.deletion
        case .cancelled:
            state.textColor = Theme.warning
        }
        updateHeaderTooltip()
        needsLayout = true
        showCompletionSummary(completion)
        flashCompletion(completion.outcomeColor)
        if revealed < target.length {
            let now = ProcessInfo.processInfo.systemUptime
            let remaining = max(0.12, deadline - now)
            let natural = RevealPlan(from: revealed, to: target.length, start: now).duration
            reveal = RevealPlan(from: revealed, to: target.length, start: now, duration: min(natural, remaining))
        }
    }

    private func showCompletionSummary(_ completion: ActivityCompletion) {
        let status = completion.activity.kind == .file ? completion.activity.diffSummary : completion.activity.exitCode.map { "EXIT \($0)" }
        summary.stringValue = [status, completion.durationLabel].compactMap { $0 }.joined(separator: " · ")
        if summary.stringValue.isEmpty { summary.stringValue = completion.resultLabel }
        summary.textColor = completion.outcomeColor
    }

    private func flashCompletion(_ color: NSColor) {
        guard let layer else { return }
        let flash = CABasicAnimation(keyPath: "borderColor")
        flash.fromValue = color.cgColor
        flash.toValue = layer.borderColor
        flash.duration = 0.2
        flash.timingFunction = CAMediaTimingFunction(name: .easeOut)
        let width = CABasicAnimation(keyPath: "borderWidth")
        width.fromValue = 2.25
        width.toValue = 1
        width.duration = 0.2
        layer.add(flash, forKey: "completionColor")
        layer.add(width, forKey: "completionWidth")
    }

    func prepareAppearance() {
        guard let layer else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.transform = CATransform3DMakeScale(0.18, 0.18, 1)
        layer.opacity = 0
        CATransaction.commit()
    }

    func animateVisibility(appearing: Bool, duration: TimeInterval) {
        guard let layer else { return }
        let fromScale: CGFloat = appearing ? 0.18 : 1
        let toScale: CGFloat = appearing ? 1 : 0.18
        let fromOpacity: Float = appearing ? 0 : 1
        let toOpacity: Float = appearing ? 1 : 0
        let scale = CABasicAnimation(keyPath: "transform.scale")
        scale.fromValue = fromScale
        scale.toValue = toScale
        scale.duration = duration
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = fromOpacity
        fade.toValue = toOpacity
        fade.duration = duration
        let group = CAAnimationGroup()
        group.animations = [scale, fade]
        group.duration = duration
        group.timingFunction = CAMediaTimingFunction(name: appearing ? .easeOut : .easeIn)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.transform = CATransform3DMakeScale(toScale, toScale, 1)
        layer.opacity = toOpacity
        layer.add(group, forKey: "visibility")
        CATransaction.commit()
    }
}
