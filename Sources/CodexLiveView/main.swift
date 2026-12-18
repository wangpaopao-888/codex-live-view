import AppKit
import CoreGraphics
import LiveCore

final class LiveViewApp: NSObject, NSApplicationDelegate {
    private var monitor: SessionMonitor?
    private var panels: [Int: ActivityPanel] = [:]
    private let capacityKey = "maximumWindows"
    private var board = ActivityBoard(capacity: UserDefaults.standard.object(forKey: "maximumWindows") as? Int ?? ActivityBoard.defaultCapacity)
    private var currentTurns: [ActivityTurn] = []
    private var activities: [Activity] = []
    private var statusItem: NSStatusItem!
    private let popover = NSPopover()
    private let controller = StatusViewController()
    private var layoutTimer: Timer?
    private var revealTimer: Timer?
    private var lastOccupied: [CGRect] = []
    private var lastScreens: [CGRect] = []
    private var paused = false
    private var healthy = false
    private var sessionCount = 0
    private var history = ActivityHistory()
    private var detailPanel: ActivityDetailPanel?
    private var expandedID: Int?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.image = NSImage(systemSymbolName: "waveform.path", accessibilityDescription: "Codex Live View")
        statusItem.button?.imagePosition = .imageLeading
        statusItem.button?.target = self
        statusItem.button?.action = #selector(toggleStatus)
        controller.onPause = { [weak self] in self?.togglePause() }
        controller.onQuit = { NSApp.terminate(nil) }
        controller.onHistory = { [weak self] completion in self?.showDetail(activity: completion.activity, completion: completion) }
        controller.onCapacityChange = { [weak self] count in self?.setCapacity(count) }
        popover.contentViewController = controller
        popover.behavior = .transient
        popover.appearance = NSAppearance(named: .darkAqua)
        popover.animates = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let home = ProcessInfo.processInfo.environment["CODEX_HOME"].map { URL(fileURLWithPath: $0) } ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex")
        let listener = SessionMonitor(root: home.appendingPathComponent("sessions")) { [weak self] tasks in
            self?.receive(tasks)
        }
        listener.onHealth = { [weak self] ok, count in
            guard let self else { return }
            if self.healthy != ok || self.sessionCount != count {
                self.healthy = ok
                self.sessionCount = count
                self.updateStatus()
            }
        }
        monitor = listener
        listener.start()
        updateStatus()
        NotificationCenter.default.addObserver(self, selector: #selector(screensChanged), name: NSApplication.didChangeScreenParametersNotification, object: nil)
        if CommandLine.arguments.contains("--status") { DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { [weak self] in self?.toggleStatus() } }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !popover.isShown { toggleStatus() }
        return false
    }

    func applicationWillTerminate(_ notification: Notification) {
        monitor?.stop()
        layoutTimer?.invalidate()
        revealTimer?.invalidate()
        for panel in panels.values { panel.closeImmediately() }
        detailPanel?.close()
    }

    @objc private func toggleStatus() {
        guard let button = statusItem.button else { return }
        if popover.isShown { popover.performClose(nil) }
        else { popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY) }
    }

    private func togglePause() {
        paused.toggle()
        reconcile()
    }

    private func receive(_ batch: ActivityBatch) {
        activities = batch.active
        currentTurns = batch.turns
        history.record(batch.recentHistory + batch.completed)
        if let names = batch.conversationNames { history.refreshConversationNames(names) }
        board.reconcile(active: batch.active, completed: batch.completed, turns: batch.turns, ended: batch.endedTurns, names: batch.conversationNames)
        if let detailPanel, let id = detailPanel.activityID, detailPanel.isVisible {
            if let completed = batch.completed.first(where: { $0.activity.id == id }) {
                detailPanel.update(activity: completed.activity, completion: completed)
            } else if let activity = batch.active.first(where: { $0.id == id }) {
                detailPanel.update(activity: activity, completion: nil)
            } else if batch.conversationNames != nil, let completed = history.entries.first(where: { $0.activity.id == id }) {
                detailPanel.update(activity: completed.activity, completion: completed)
            }
        }
        reconcile()
    }

    private func makePanel(_ slot: ActivityBoardSlot) -> ActivityPanel {
        let panel = ActivityPanel(activity: slot.activity)
        let id = slot.id
        panel.onExpand = { [weak self] in self?.toggleExpanded(id) }
        panel.onDetail = { [weak self] in
            guard let self, let displayed = self.panels[id] else { return }
            self.showDetail(activity: displayed.activity, completion: displayed.completion)
        }
        return panel
    }

    private func setCapacity(_ amount: Int) {
        board.setCapacity(amount)
        UserDefaults.standard.set(board.capacity, forKey: capacityKey)
        if let expandedID, board.slots[expandedID] == nil { self.expandedID = nil }
        board.reconcile(active: activities, completed: [], turns: currentTurns, ended: [])
        reconcile()
    }

    private func toggleExpanded(_ id: Int) {
        guard panels[id] != nil else { return }
        if let previous = expandedID { panels[previous]?.expanded = false }
        expandedID = expandedID == id ? nil : id
        if let expandedID { panels[expandedID]?.expanded = true }
        place(force: true)
    }

    private func showDetail(activity: Activity, completion: ActivityCompletion?) {
        popover.performClose(nil)
        if detailPanel == nil { detailPanel = ActivityDetailPanel() }
        detailPanel?.show(activity: activity, completion: completion)
        place(force: true)
    }

    private func removePanel(_ id: Int) {
        panels.removeValue(forKey: id)
        if expandedID == id { expandedID = nil }
    }

    private func dismissUnusedPanels() {
        for id in panels.keys.filter({ board.slots[$0] == nil }) {
            guard let panel = panels[id], !panel.isDismissing else { continue }
            panel.dismiss { [weak self, weak panel] in
                guard let self, let panel, self.panels[id] === panel, self.board.slots[id] == nil else { return }
                self.removePanel(id)
                self.updateTimers()
            }
        }
    }

    private func reconcile() {
        if paused {
                expandedID = nil
            for (id, panel) in panels where !panel.isDismissing {
                panel.dismiss { [weak self, weak panel] in
                    guard let self, let panel, self.panels[id] === panel else { return }
                    self.removePanel(id)
                    self.updateTimers()
                }
            }
            for slot in board.slots.values.filter(\.turnEnded) { board.release(slotID: slot.id, activityID: slot.activity.id) }
            updateTimers()
            updateStatus()
            return
        }
        dismissUnusedPanels()
        for slot in board.slots.values.sorted(by: { $0.id < $1.id }) {
            let panel = panels[slot.id] ?? makePanel(slot)
            panels[slot.id] = panel
            panel.present(slot.activity, completion: slot.completion, turnEnded: slot.turnEnded)
        }
        place(force: true)
        for slot in board.slots.values where slot.turnEnded {
            guard let panel = panels[slot.id] else { continue }
            let id = slot.id
            let activityID = slot.activity.id
            panel.finishTurn { [weak self, weak panel] in
                guard let self, let panel, self.panels[id] === panel else { return }
                self.board.release(slotID: id, activityID: activityID)
                self.removePanel(id)
                self.board.reconcile(active: self.activities, completed: [], turns: self.currentTurns, ended: [])
                self.reconcile()
            }
        }
        updateTimers()
        updateStatus()
    }

    private func updateTimers() {
        if panels.isEmpty {
            layoutTimer?.invalidate()
            layoutTimer = nil
            lastScreens = []
            lastOccupied = []
        } else if layoutTimer == nil {
            layoutTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
                self?.place(force: false)
            }
            layoutTimer?.tolerance = 0.2
        }
        if panels.values.contains(where: \.needsReveal) {
            if revealTimer == nil {
                let timer = Timer(timeInterval: 1 / 30, repeats: true) { [weak self] _ in self?.advanceReveal() }
                RunLoop.main.add(timer, forMode: .common)
                revealTimer = timer
            }
        } else {
            revealTimer?.invalidate()
            revealTimer = nil
        }
    }

    private func advanceReveal() {
        let now = ProcessInfo.processInfo.systemUptime
        for panel in panels.values where panel.needsReveal { panel.advance(at: now) }
        if !panels.values.contains(where: \.needsReveal) {
            revealTimer?.invalidate()
            revealTimer = nil
        }
    }

    @objc private func screensChanged() { place(force: true) }

    private func place(force: Bool) {
        guard !paused, !board.slots.isEmpty, let first = NSScreen.screens.first else { return }
        let screens = NSScreen.screens.map(\.visibleFrame)
        var occupied = otherWindows(top: first.frame.maxY)
        if let detailPanel, detailPanel.isVisible { occupied.append(detailPanel.frame) }
        if !force && lastOccupied == occupied && lastScreens == screens { return }
        lastOccupied = occupied
        lastScreens = screens
        let ordered = board.slots.values.sorted { $0.id < $1.id }
        let requests = ordered.compactMap { slot -> LayoutRequest? in
            guard let panel = panels[slot.id] else { return nil }
            let base = PanelLayout.size(for: slot.activity)
            let focused = expandedID == slot.id
            let expanded = (slot.isRunning || focused) ? PanelLayout.expandedSize(for: slot.activity, manuallyExpanded: focused) : base
            let needsGrowth = expanded.width > base.width + 18 || expanded.height > base.height + 18
            let desired = needsGrowth ? expanded : base
            return LayoutRequest(id: String(slot.id), desired: desired, previous: panel.layoutFrame,
                                 group: slot.activity.group, affinity: slot.activity.context.projectKey.isEmpty ? slot.activity.turnKey : slot.activity.context.projectKey,
                                 focused: focused, growing: slot.isRunning && needsGrowth,
                                 maximumArea: 3 * base.width * base.height)
        }
        let completedIDs = ordered.filter { $0.completion != nil && !$0.turnEnded && $0.id != expandedID }
            .sorted { ($0.completion?.finishedAt ?? $0.activity.began) < ($1.completion?.finishedAt ?? $1.activity.began) }
            .map { String($0.id) }
        let plan = PanelLayout.arrangeForGrowth(requests, screens: screens, occupied: occupied, completedIDs: completedIDs)
        if let retired = plan.retiredID, let id = Int(retired), let slot = board.slots[id],
           board.retireCompleted(slotID: id, activityID: slot.activity.id) {
            dismissUnusedPanels()
            updateStatus()
        }
        let frames = plan.frames
        for slot in ordered {
            guard let panel = panels[slot.id], let frame = frames[String(slot.id)] else { continue }
            if !panel.isVisible { panel.show(at: frame) }
            else { panel.animateLayout(to: frame) }
        }
    }

    private func otherWindows(top: CGFloat) -> [CGRect] {
        guard let rows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return [] }
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let frames: [CGRect] = rows.compactMap { row in
            guard (row[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value != ownPID,
                  (row[kCGWindowLayer as String] as? NSNumber)?.intValue == 0,
                  (row[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1 > 0.01,
                  let bounds = row[kCGWindowBounds as String] as? [String: CGFloat],
                  let x = bounds["X"], let y = bounds["Y"], let w = bounds["Width"], let h = bounds["Height"], w > 100, h > 90 else { return nil }
            return CGRect(x: x, y: top - y - h, width: w, height: h)
        }
        return Array(frames.prefix(35))
    }

    private func updateStatus() {
        statusItem.button?.title = paused ? "暂停" : (board.slots.isEmpty ? "" : " \(board.slots.count)/\(board.capacity)")
        statusItem.button?.toolTip = "Codex Live View · \(paused ? "已暂停" : "\(activities.count) 个活动任务 · \(board.slots.count)/\(board.capacity) 窗口")"
        controller.update(healthy: healthy, paused: paused, activities: activities, sessionCount: sessionCount, history: history.entries,
                          slotCount: board.slots.count, pendingCount: board.pendingCount, turnCount: Set(currentTurns.map(\.rootID)).count, capacity: board.capacity)
    }
}

final class StatusViewController: NSViewController {
    var onPause: (() -> Void)?
    var onQuit: (() -> Void)?
    var onHistory: ((ActivityCompletion) -> Void)?
    var onCapacityChange: ((Int) -> Void)?
    private let status = label("正在连接…", size: 11, weight: .medium, color: Theme.muted)
    private let count = label("0", size: 30, weight: .semibold)
    private let terminalCount = label("0", size: 18, weight: .semibold, color: Theme.terminal, mono: true)
    private let fileCount = label("0", size: 18, weight: .semibold, color: Theme.file, mono: true)
    private let descriptionLabel = label("等待 Codex 的实时任务", size: 11, color: Theme.muted)
    private let limitValue = label("6", size: 16, weight: .semibold, color: Theme.ink, mono: true)
    private let minusButton = NSButton(title: "−", target: nil, action: nil)
    private let plusButton = NSButton(title: "+", target: nil, action: nil)
    private var capacity = ActivityBoard.defaultCapacity
    private let pauseButton = NSButton(title: "暂停显示", target: nil, action: nil)
    private let historyList = HistoryList()
    private let historyCount = label(size: 10, color: Theme.quiet, mono: true)
    private let emptyHistory = label("完成的真实任务会显示在这里", size: 11, color: Theme.quiet)

    override func loadView() {
        let root = layerView(color: Theme.canvas)
        root.frame.size = NSSize(width: 360, height: 462)
        view = root
        let icon = NSImageView(image: NSImage(systemSymbolName: "waveform.path", accessibilityDescription: nil)!)
        icon.contentTintColor = Theme.terminal
        icon.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 22, weight: .semibold)
        icon.frame = CGRect(x: 16, y: 420, width: 27, height: 24)
        let title = label("CODEX LIVE VIEW", size: 12, weight: .semibold, mono: true)
        title.frame = CGRect(x: 51, y: 429, width: 290, height: 15)
        status.frame = CGRect(x: 51, y: 412, width: 290, height: 15)
        let metric = layerView(color: Theme.panel, radius: 10)
        metric.layer?.borderColor = Theme.border.cgColor
        metric.layer?.borderWidth = 1
        metric.frame = CGRect(x: 15, y: 319, width: 330, height: 81)
        count.frame = CGRect(x: 15, y: 33, width: 92, height: 36)
        let active = label("活动任务", size: 10, color: Theme.muted)
        active.frame = CGRect(x: 16, y: 14, width: 91, height: 14)
        let separator = layerView(color: Theme.border)
        separator.frame = CGRect(x: 115, y: 11, width: 1, height: 59)
        terminalCount.frame = CGRect(x: 133, y: 34, width: 77, height: 24)
        let terminalLabel = label("终端", size: 10, color: Theme.muted)
        terminalLabel.frame = CGRect(x: 133, y: 16, width: 75, height: 14)
        fileCount.frame = CGRect(x: 231, y: 34, width: 78, height: 24)
        let fileLabel = label("文件", size: 10, color: Theme.muted)
        fileLabel.frame = CGRect(x: 231, y: 16, width: 75, height: 14)
        for v in [count, active, separator, terminalCount, terminalLabel, fileCount, fileLabel] { metric.addSubview(v) }
        descriptionLabel.frame = CGRect(x: 17, y: 296, width: 326, height: 16)
        let limitPanel = layerView(color: Theme.panel, radius: 7)
        limitPanel.layer?.borderColor = Theme.border.cgColor
        limitPanel.layer?.borderWidth = 1
        limitPanel.frame = CGRect(x: 15, y: 260, width: 330, height: 30)
        let limitTitle = label("窗口上限", size: 11, weight: .medium)
        limitTitle.frame = CGRect(x: 12, y: 7, width: 160, height: 16)
        for (button, action, title) in [(minusButton, #selector(decreaseLimit), "减少窗口上限"), (plusButton, #selector(increaseLimit), "增加窗口上限")] {
            button.target = self
            button.action = action
            button.bezelStyle = .rounded
            button.setAccessibilityLabel(title)
            button.toolTip = title
            limitPanel.addSubview(button)
        }
        minusButton.frame = CGRect(x: 222, y: 3, width: 29, height: 24)
        limitValue.frame = CGRect(x: 251, y: 5, width: 39, height: 20)
        limitValue.alignment = .center
        limitValue.setAccessibilityLabel("当前窗口上限")
        plusButton.frame = CGRect(x: 291, y: 3, width: 29, height: 24)
        limitPanel.addSubview(limitTitle)
        limitPanel.addSubview(limitValue)
        let historyTitle = label("最近任务", size: 12, weight: .semibold)
        historyTitle.frame = CGRect(x: 17, y: 238, width: 150, height: 17)
        historyCount.frame = CGRect(x: 265, y: 239, width: 78, height: 14)
        historyCount.alignment = .right
        historyList.view.frame = CGRect(x: 15, y: 51, width: 330, height: 180)
        historyList.onSelect = { [weak self] completion in self?.onHistory?(completion) }
        emptyHistory.frame = CGRect(x: 20, y: 130, width: 320, height: 18)
        emptyHistory.alignment = .center
        pauseButton.target = self
        pauseButton.action = #selector(pause)
        pauseButton.bezelStyle = .rounded
        pauseButton.frame = CGRect(x: 14, y: 12, width: 224, height: 30)
        let quit = NSButton(title: "退出", target: self, action: #selector(quit))
        quit.bezelStyle = .rounded
        quit.frame = CGRect(x: 242, y: 12, width: 103, height: 30)
        for v in [icon, title, status, metric, descriptionLabel, limitPanel, historyTitle, historyCount, historyList.view, emptyHistory, pauseButton, quit] { root.addSubview(v) }
        preferredContentSize = root.frame.size
    }

    func update(healthy: Bool, paused: Bool, activities: [Activity], sessionCount: Int, history: [ActivityCompletion], slotCount: Int, pendingCount: Int, turnCount: Int, capacity: Int) {
        _ = view
        status.stringValue = paused ? "●  显示已暂停" : (healthy ? "●  本地会话监听中" : "●  等待会话目录")
        status.textColor = paused ? Theme.warning : (healthy ? Theme.file : Theme.muted)
        count.stringValue = "\(activities.count)"
        terminalCount.stringValue = "\(activities.filter { $0.kind == .terminal }.count)"
        fileCount.stringValue = "\(activities.filter { $0.kind == .file }.count)"
        descriptionLabel.stringValue = slotCount == 0 ? "等待 Codex 的实时任务" : "\(slotCount)/\(capacity) 个常驻窗口 · \(turnCount) 轮对话" + (pendingCount > 0 ? " · \(pendingCount) 排队" : "")
        self.capacity = capacity
        limitValue.stringValue = String(capacity)
        minusButton.isEnabled = capacity > 1
        plusButton.isEnabled = capacity < ActivityBoard.maximumCapacity
        pauseButton.title = paused ? "恢复显示" : "暂停显示"
        historyList.update(history)
        historyCount.stringValue = "\(history.count) 条"
        emptyHistory.isHidden = !history.isEmpty
        historyList.view.isHidden = history.isEmpty
    }

    @objc private func decreaseLimit() { if capacity > 1 { onCapacityChange?(capacity - 1) } }
    @objc private func increaseLimit() { if capacity < ActivityBoard.maximumCapacity { onCapacityChange?(capacity + 1) } }
    @objc private func pause() { onPause?() }
    @objc private func quit() { onQuit?() }
}

let app = NSApplication.shared
let delegate = LiveViewApp()
app.delegate = delegate
app.run()
