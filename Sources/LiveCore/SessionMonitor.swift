import Foundation

/// Tails only appended bytes, retaining bounded partial lines across reads.
public final class SessionMonitor {
    private struct Cursor {
        var offset: UInt64
        var pending = Data()
        var discardUntilNewline = false
        var metadataRead = false
    }

    private let root: URL
    private let queue = DispatchQueue(label: "liveview.session-monitor", qos: .utility)
    private let store = ActivityStore()
    private var displayRedactor = DisplayRedactor()
    private let conversationCatalog: ConversationCatalog
    private var cursors: [URL: Cursor] = [:]
    private var files: [URL] = []
    private var timer: DispatchSourceTimer?
    private var scanTick = 0
    private var initialized = false
    private let startedAt = Date()
    private let onUpdate: (ActivityBatch) -> Void
    public var onHealth: ((Bool, Int) -> Void)?

    public init(root: URL, onUpdate: @escaping (ActivityBatch) -> Void) {
        self.root = root
        self.conversationCatalog = ConversationCatalog(home: root.deletingLastPathComponent())
        self.onUpdate = onUpdate
    }

    public func start() {
        guard timer == nil else { return }
        let source = DispatchSource.makeTimerSource(queue: queue)
        source.schedule(deadline: .now(), repeating: .milliseconds(250), leeway: .milliseconds(45))
        source.setEventHandler { [weak self] in self?.tick() }
        timer = source
        source.resume()
    }

    public func stop() { timer?.cancel(); timer = nil }

    private func discover() {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .contentModificationDateKey, .fileSizeKey]
        guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles]) else {
            DispatchQueue.main.async { [weak self] in self?.onHealth?(false, 0) }
            return
        }
        var discovered: [URL] = []
        for case let url as URL in enumerator where url.pathExtension == "jsonl" {
            guard let values = try? url.resourceValues(forKeys: keys), values.isRegularFile == true else { continue }
            discovered.append(url)
            guard cursors[url] == nil else { continue }
            let size = UInt64(max(values.fileSize ?? 0, 0))
            if initialized { cursors[url] = Cursor(offset: 0) }
            else if let modified = values.contentModificationDate, Date().timeIntervalSince(modified) < 900 {
                let offset = size > 1_048_576 ? size - 1_048_576 : 0
                cursors[url] = Cursor(offset: offset, discardUntilNewline: offset > 0)
            } else { cursors[url] = Cursor(offset: size) }
        }
        // Stale removed files cannot keep active windows open.
        let present = Set(discovered)
        for missing in cursors.keys.filter({ !present.contains($0) }) {
            store.forget(session: missing.path)
            cursors.removeValue(forKey: missing)
        }
        files = discovered
        initialized = true
        DispatchQueue.main.async { [weak self] in self?.onHealth?(true, discovered.count) }
    }

    private func tick() {
        let before = store.active
        let beforeTurns = store.runningTurns
        if scanTick % 12 == 0 { discover() }
        let names = scanTick % 4 == 0 ? conversationCatalog.refresh() : nil
        if let names { store.updateConversationNames(names) }
        scanTick += 1
        for file in files { read(file) }
        // Short tasks can begin and finish during the same read. Keep their final snapshots,
        // while ignoring completed records replayed from before this monitor started.
        let ended = store.drainTurnEnds().filter { $0.finishedAt >= startedAt.addingTimeInterval(-0.005) }
        let drained = store.drainCompletions()
        let completed = drained.filter { $0.finishedAt >= startedAt.addingTimeInterval(-0.005) }
        let recent = Array(drained.filter { $0.finishedAt >= startedAt.addingTimeInterval(-900) }.sorted { $0.finishedAt > $1.finishedAt }.prefix(80))
        if store.active != before || store.runningTurns != beforeTurns || !ended.isEmpty || !completed.isEmpty || !recent.isEmpty || names != nil {
            let activities = store.active.values.sorted { a, b in a.began == b.began ? a.id < b.id : a.began < b.began }
            let turns = Array(store.runningTurns.values)
            let batch = ActivityBatch(active: activities, completed: completed, recentHistory: recent, conversationNames: names, turns: turns, endedTurns: ended)
            let displayBatch = displayRedactor.redact(batch)
            DispatchQueue.main.async { [onUpdate] in onUpdate(displayBatch) }
        }
    }

    private static func relevant(_ prefix: String) -> Bool {
        // Most rollout data is conversation text, reasoning or token accounting. Avoid decoding it.
        if prefix.contains("\"type\":\"session_meta\"") || prefix.contains("\"type\":\"turn_context\"") { return true }
        if prefix.contains("response_item") {
            return prefix.contains("function_call") || prefix.contains("custom_tool_call")
        }
        if prefix.contains("event_msg") {
            if prefix.contains("item_completed") || prefix.contains("item_started") {
                let lower = prefix.lowercased()
                return lower.contains("commandexecution") || lower.contains("filechange") ||
                    !prefix.contains("\"item\":{\"type\":")
            }
            return ["task_started", "turn_started", "task_complete", "turn_aborted", "turn_complete", "session_end", "exec_command_", "patch_apply_", "command_execution_"].contains { prefix.contains($0) }
        }
        return prefix.contains("item.") || prefix.contains("turn.")
    }

    private func read(_ url: URL) {
        guard var cursor = cursors[url],
              let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size]) as? NSNumber else { return }
        if size.uint64Value < cursor.offset {
            cursor = Cursor(offset: 0)
            store.forget(session: url.path)
        }
        guard size.uint64Value > cursor.offset, let handle = try? FileHandle(forReadingFrom: url) else { return }
        defer { try? handle.close(); cursors[url] = cursor }
        do {
            if !cursor.metadataRead, cursor.offset > 0 {
                try handle.seek(toOffset: 0)
                if let head = try handle.read(upToCount: 2_097_152), let newline = head.firstIndex(of: 10) {
                    let first = head[..<newline]
                    if String(decoding: first.prefix(512), as: UTF8.self).contains("session_meta") {
                        _ = store.ingest(Data(first), session: url.path)
                    }
                }
                cursor.metadataRead = true
            }
            try handle.seek(toOffset: cursor.offset)
            guard let bytes = try handle.read(upToCount: 1_048_576), !bytes.isEmpty else { return }
            cursor.offset += UInt64(bytes.count)
            cursor.pending.append(bytes)
            var start = cursor.pending.startIndex
            while let newline = cursor.pending[start...].firstIndex(of: 10) {
                if !cursor.discardUntilNewline && newline > start {
                    let line = cursor.pending[start..<newline]
                    // Skip opaque message/reasoning records without parsing their potentially enormous payloads.
                    let prefix = String(decoding: line.prefix(512), as: UTF8.self)
                    if line.count < 8_388_608, Self.relevant(prefix) {
                        _ = store.ingest(Data(line), session: url.path)
                        if prefix.contains("session_meta") { cursor.metadataRead = true }
                    }
                }
                cursor.discardUntilNewline = false
                start = cursor.pending.index(after: newline)
            }
            cursor.pending = Data(cursor.pending[start...])
            if cursor.pending.count > 8_388_608 { cursor.pending.removeAll(keepingCapacity: false); cursor.discardUntilNewline = true }
        } catch { /* A concurrent appender or rotation is retried on the next tick. */ }
    }
}
