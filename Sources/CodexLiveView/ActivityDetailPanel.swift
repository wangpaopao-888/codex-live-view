import AppKit
import LiveCore

/// An explicitly opened, reusable read-only task inspector for hover actions and history.
final class ActivityDetailPanel: NSPanel {
    private let inspector = ActivityDetailView()
    private(set) var activityID: String?

    init() {
        super.init(contentRect: CGRect(x: 0, y: 0, width: 680, height: 500),
                   styleMask: [.titled, .closable, .resizable, .utilityWindow], backing: .buffered, defer: false)
        title = "Codex Live View · 任务详情"
        appearance = NSAppearance(named: .darkAqua)
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        isFloatingPanel = true
        level = .floating
        minSize = CGSize(width: 360, height: 250)
        contentView = inspector
    }

    override var canBecomeKey: Bool { true }

    func show(activity: Activity, completion: ActivityCompletion?) {
        activityID = activity.id
        title = activity.context.windowName + " · 任务详情"
        inspector.update(activity: activity, completion: completion)
        if !isVisible { center() }
        makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func update(activity: Activity, completion: ActivityCompletion?) {
        guard isVisible, activityID == activity.id else { return }
        title = activity.context.windowName + " · 任务详情"
        inspector.update(activity: activity, completion: completion)
    }

    override func cancelOperation(_ sender: Any?) { close() }
}

private final class ActivityDetailView: NSView {
    private let heading = label(size: 15, weight: .semibold)
    private let context = label(size: 11, weight: .medium, color: Theme.muted)
    private let path = label(size: 10, color: Theme.quiet, mono: true)
    private let status = label(size: 10, weight: .semibold, color: Theme.file, mono: true)
    private let separator = layerView(color: Theme.border)
    private let scroll = NSScrollView()
    private let editor = CodeTextView()
    private let footer = layerView(color: Theme.canvas)
    private let footerLabel = label("本地真实任务记录", size: 10, color: Theme.muted)
    private var copyButton: ActivityToolButton!
    private var activity: Activity?
    private var gutter: CodeGutter?

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = Theme.panel.cgColor
        copyButton = ActivityToolButton(symbol: "doc.on.doc", description: "复制任务内容", target: self, action: #selector(copyContent))
        for view in [heading, context, path, status, separator, scroll, footer, copyButton!] as [NSView] { addSubview(view) }
        footer.addSubview(footerLabel)
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.borderType = .noBorder
        editor.isEditable = false
        editor.isSelectable = true
        editor.drawsBackground = false
        editor.font = CodeSyntax.font
        editor.textContainerInset = CGSize(width: 14, height: 14)
        editor.textContainer?.lineFragmentPadding = 0
        editor.textContainer?.widthTracksTextView = true
        editor.isVerticallyResizable = true
        editor.autoresizingMask = [.width]
        editor.layoutManager?.allowsNonContiguousLayout = true
        scroll.documentView = editor
    }

    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        let w = bounds.width, h = bounds.height
        let headerHeight: CGFloat = 88
        heading.frame = CGRect(x: 16, y: h - 28, width: max(0, w - 100), height: 21)
        context.frame = CGRect(x: 16, y: h - 47, width: max(0, w - 175), height: 15)
        status.frame = CGRect(x: max(16, w - 156), y: h - 46, width: min(139, w / 2), height: 14)
        status.alignment = .right
        path.frame = CGRect(x: 16, y: h - 66, width: max(0, w - 32), height: 14)
        copyButton.frame = CGRect(x: max(8, w - 43), y: h - 31, width: 28, height: 25)
        separator.frame = CGRect(x: 0, y: h - headerHeight, width: w, height: 1)
        footer.frame = CGRect(x: 0, y: 0, width: w, height: 31)
        footerLabel.frame = CGRect(x: 16, y: 9, width: max(0, w - 30), height: 13)
        scroll.frame = CGRect(x: 1, y: 31, width: max(1, w - 2), height: max(1, h - headerHeight - 31))
        editor.frame.size.width = max(1, scroll.contentSize.width)
        editor.textContainer?.containerSize = CGSize(width: max(1, scroll.contentSize.width), height: CGFloat.greatestFiniteMagnitude)
        gutter?.needsDisplay = true
    }

    func update(activity new: Activity, completion: ActivityCompletion?) {
        let changed = activity?.id != new.id || activity?.body != new.body || activity?.output != new.output
        activity = new
        heading.stringValue = new.title
        context.stringValue = new.context.windowName + "  ·  " + new.context.label
        context.toolTip = new.context.windowName
        context.textColor = Theme.identityColor(new.context)
        path.stringValue = new.detail.isEmpty ? new.context.workingDirectory : new.detail
        if let completion {
            status.stringValue = [completion.resultLabel, completion.durationLabel].compactMap { $0 }.joined(separator: " · ")
            status.textColor = completion.outcomeColor
            footerLabel.stringValue = "完成于 \(completion.finishedAt.formatted(date: .omitted, time: .standard))  ·  本地真实任务记录"
        } else {
            status.stringValue = "● LIVE"
            status.textColor = Theme.file
            footerLabel.stringValue = "正在同步本地任务记录"
        }
        guard changed else { return }
        let isFile = new.kind == .file
        if isFile && gutter == nil {
            let ruler = CodeGutter(scroll: scroll, editor: editor)
            gutter = ruler
            scroll.verticalRulerView = ruler
        }
        scroll.hasVerticalRuler = isFile
        scroll.rulersVisible = isFile
        let content = CodeSyntax.render(new)
        editor.textStorage?.setAttributedString(content)
        editor.trimLineStarts(to: 0)
        editor.appendLineStarts(from: content.string as NSString, range: NSRange(location: 0, length: content.length))
        gutter?.needsDisplay = true
        if new.kind == .terminal && !new.output.isEmpty { editor.scrollRangeToVisible(NSRange(location: content.length, length: 0)) }
        else { editor.scrollToBeginningOfDocument(nil) }
        needsLayout = true
    }

    @objc private func copyContent() {
        guard let activity else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(activity.clipboardText, forType: .string)
        copyButton.setSymbol("checkmark", label: "已复制")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.65) { [weak self] in self?.copyButton.setSymbol("doc.on.doc", label: "复制任务内容") }
    }
}
