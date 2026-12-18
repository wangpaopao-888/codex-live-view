import AppKit
import LiveCore

final class HistoryList: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    let view = NSScrollView()
    private let table = NSTableView()
    private(set) var entries: [ActivityCompletion] = []
    var onSelect: ((ActivityCompletion) -> Void)?

    override init() {
        super.init()
        view.drawsBackground = false
        view.borderType = .noBorder
        view.scrollerStyle = .overlay
        view.autohidesScrollers = true
        view.hasVerticalScroller = true
        table.backgroundColor = .clear
        table.autoresizingMask = [.width]
        table.headerView = nil
        table.rowHeight = 44
        table.intercellSpacing = CGSize(width: 0, height: 1)
        table.selectionHighlightStyle = .none
        table.usesAlternatingRowBackgroundColors = false
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("task"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(selectRow)
        view.documentView = table
    }

    func update(_ entries: [ActivityCompletion]) {
        guard self.entries != entries else { return }
        self.entries = entries
        table.reloadData()
    }

    func numberOfRows(in tableView: NSTableView) -> Int { entries.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard entries.indices.contains(row) else { return nil }
        let identifier = NSUserInterfaceItemIdentifier("history-row")
        let cell = tableView.makeView(withIdentifier: identifier, owner: self) as? HistoryCell ?? HistoryCell()
        cell.identifier = identifier
        cell.update(entries[row])
        return cell
    }

    @objc private func selectRow() {
        let row = table.clickedRow
        guard entries.indices.contains(row) else { return }
        let completion = entries[row]
        table.deselectAll(nil)
        onSelect?(completion)
    }
}

private final class HistoryCell: NSTableCellView {
    private let icon = NSImageView()
    private let name = label(size: 11.5, weight: .semibold)
    private let meta = label(size: 9.5, color: Theme.muted)
    private let result = label(size: 9.5, weight: .medium, color: Theme.muted, mono: true)
    private let arrow = NSImageView(image: NSImage(systemSymbolName: "chevron.right", accessibilityDescription: "查看详情")!)
    private let separator = layerView(color: Theme.border)
    private var hoverArea: NSTrackingArea?

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 6
        icon.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 13, weight: .medium)
        arrow.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 9, weight: .semibold)
        arrow.contentTintColor = Theme.quiet
        for view in [icon, name, meta, result, arrow, separator] { addSubview(view) }
    }

    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        let w = bounds.width
        icon.frame = CGRect(x: 9, y: 15, width: 18, height: 16)
        name.frame = CGRect(x: 34, y: 22, width: max(0, w - 119), height: 15)
        meta.frame = CGRect(x: 34, y: 7, width: max(0, w - 119), height: 12)
        result.frame = CGRect(x: max(34, w - 101), y: 16, width: 77, height: 12)
        result.alignment = .right
        arrow.frame = CGRect(x: max(26, w - 17), y: 16, width: 10, height: 12)
        separator.frame = CGRect(x: 34, y: 0, width: max(0, w - 46), height: 1)
    }

    func update(_ completion: ActivityCompletion) {
        let activity = completion.activity
        name.stringValue = activity.title
        meta.stringValue = activity.context.windowName
        meta.toolTip = activity.context.windowName + " · " + activity.context.label
        meta.textColor = Theme.identityColor(activity.context)
        let marker = completion.outcome == .completed ? "✓" : (completion.outcome == .failed ? "×" : "■")
        result.stringValue = completion.durationLabel.map { "\(marker) \($0)" } ?? completion.resultLabel
        result.textColor = completion.outcomeColor
        icon.image = NSImage(systemSymbolName: activity.kind == .file ? "chevron.left.forwardslash.chevron.right" : TerminalAppearance(command: activity.body).symbol, accessibilityDescription: nil)
        icon.contentTintColor = completion.outcomeColor
        toolTip = "\(activity.context.windowName) · \(completion.resultLabel) · \(completion.finishedAt.formatted(date: .omitted, time: .standard))"
    }

    override func updateTrackingAreas() {
        if let hoverArea { removeTrackingArea(hoverArea) }
        let area = NSTrackingArea(rect: bounds, options: [.activeAlways, .mouseEnteredAndExited, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area)
        hoverArea = area
        super.updateTrackingAreas()
    }

    override func mouseEntered(with event: NSEvent) { layer?.backgroundColor = Theme.header.cgColor }
    override func mouseExited(with event: NSEvent) { layer?.backgroundColor = NSColor.clear.cgColor }
}
