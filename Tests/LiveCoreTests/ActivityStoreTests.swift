import XCTest
import CoreGraphics
@testable import LiveCore

final class ActivityStoreTests: XCTestCase {
    private func record(_ type: String, _ payload: [String: Any]) -> Data {
        try! JSONSerialization.data(withJSONObject: ["type": type, "payload": payload])
    }

    func testParallelCommandsCloseIndividually() {
        let store = ActivityStore()
        let input = #"await Promise.all([tools.exec_command({cmd:"sleep 8"}),tools.exec_command({cmd:"echo ready"})])"#
        store.ingest(record("response_item", ["type": "custom_tool_call", "name": "exec", "call_id": "batch", "input": input]), session: "s")
        XCTAssertEqual(store.active.count, 2)
        store.ingest(record("event_msg", ["type": "item_completed", "item": ["type": "CommandExecution", "id": "one", "command": "['/bin/zsh', '-lc', 'echo ready']", "status": "completed"]]), session: "s")
        XCTAssertEqual(store.active.values.map(\.body), ["sleep 8"])
        store.ingest(record("event_msg", ["type": "item_completed", "item": ["type": "CommandExecution", "id": "two", "command": "sleep 8", "status": "failed"]]), session: "s")
        XCTAssertTrue(store.active.isEmpty)
    }

    func testPatchCreatesSeparateFilePanelsAndTurnAbortClears() {
        let store = ActivityStore()
        let patch = "*** Begin Patch\n*** Update File: a.swift\n@@\n-let a = 1\n+let a = 2\n*** Add File: b.swift\n+func b() {}\n*** End Patch"
        store.ingest(record("response_item", ["type": "custom_tool_call", "name": "apply_patch", "call_id": "p", "input": patch]), session: "s")
        XCTAssertEqual(Set(store.active.values.map(\.title)), ["a.swift", "b.swift"])
        XCTAssertTrue(store.active.values.first(where: { $0.title == "a.swift" })!.body.contains("+let a = 2"))
        store.ingest(record("event_msg", ["type": "turn_aborted"]), session: "s")
        XCTAssertTrue(store.active.isEmpty)
    }

    func testPendingProcessOutputAndCompletion() {
        let store = ActivityStore()
        store.ingest(record("response_item", ["type": "function_call", "name": "exec_command", "call_id": "c", "arguments": #"{"cmd":"sleep 5"}"#]), session: "s")
        XCTAssertEqual(store.active.values.first?.statusLabel(), "运行中")
        store.ingest(record("response_item", ["type": "function_call_output", "call_id": "c", "output": "Process running with session ID 1234\nstarted"]), session: "s")
        XCTAssertEqual(store.active.values.first?.processID, "1234")
        XCTAssertEqual(store.active.values.first?.statusLabel(), "等待反馈")
        XCTAssertTrue(store.active.values.first?.output.contains("started") == true)
        store.ingest(record("response_item", ["type": "function_call", "name": "write_stdin", "call_id": "p", "arguments": #"{"session_id":1234,"chars":""}"#]), session: "s")
        XCTAssertEqual(store.active.values.first?.statusLabel(), "运行中")
        store.ingest(record("response_item", ["type": "function_call_output", "call_id": "p", "output": "Process exited with code 0"]), session: "s")
        XCTAssertTrue(store.active.isEmpty)
        let completion = store.drainCompletions().first!
        XCTAssertEqual(completion.activity.statusLabel(outcome: completion.outcome), "运行结束")
    }

    func testHeredocUsesActualContent() {
        let command = "cd app && echo build; cat > src/main.swift <<'EOF'\nimport Foundation\nlet answer = 42\nEOF"
        let files = shellFiles(command)
        XCTAssertEqual(files.first?.title, "main.swift")
        XCTAssertEqual(files.first?.body, "import Foundation\nlet answer = 42")
    }

    func testLayoutPrefersUnoccupiedSpace() {
        let screens = [CGRect(x: 0, y: 0, width: 1200, height: 800)]
        let occupied = [CGRect(x: 0, y: 0, width: 750, height: 800)]
        let tasks = [LayoutRequest(id: "a", desired: CGSize(width: 340, height: 180)), LayoutRequest(id: "b", desired: CGSize(width: 340, height: 180))]
        let frames = PanelLayout.arrange(tasks, screens: screens, occupied: occupied)
        XCTAssertEqual(frames.count, 2)
        XCTAssertFalse(frames["a"]!.intersects(occupied[0]))
        XCTAssertFalse(frames["b"]!.intersects(occupied[0]))
        XCTAssertFalse(frames["a"]!.intersects(frames["b"]!))
    }

    func testAllTasksRepresentedOnCrowdedDesktop() {
        let screen = CGRect(x: 0, y: 0, width: 800, height: 600)
        let tasks = (0..<20).map { LayoutRequest(id: "\($0)", desired: CGSize(width: 550, height: 400)) }
        let frames = PanelLayout.arrange(tasks, screens: [screen], occupied: [screen])
        XCTAssertEqual(frames.count, tasks.count)
        for (id, frame) in frames {
            XCTAssertTrue(screen.contains(frame))
            XCTAssertLessThanOrEqual(frame.width, screen.width * 0.48)
            XCTAssertLessThanOrEqual(frame.height, screen.height * 0.48)
            for (otherID, other) in frames where otherID != id { XCTAssertFalse(frame.intersects(other)) }
        }
    }
}

extension ActivityStoreTests {
    func testMultipleBackgroundCommandsRetainTheirOwnOutput() {
        let store = ActivityStore()
        let input = #"await Promise.all([tools.exec_command({cmd:"sleep 8"}),tools.exec_command({cmd:"sleep 9"})])"#
        store.ingest(record("response_item", ["type": "custom_tool_call", "name": "exec", "call_id": "batch", "input": input]), session: "s")
        let results: [[String: Any]] = [
            ["type": "text", "text": #"{"session_id":42,"output":"first\n"}"#],
            ["type": "text", "text": #"{"session_id":43,"output":"second\n"}"#]
        ]
        store.ingest(record("response_item", ["type": "custom_tool_call_output", "call_id": "batch", "output": results]), session: "s")
        XCTAssertEqual(store.active.values.first(where: { $0.body == "sleep 8" })?.processID, "42")
        XCTAssertEqual(store.active.values.first(where: { $0.body == "sleep 9" })?.output, "second\n")
        store.ingest(record("event_msg", ["type": "item_completed", "item": ["type": "CommandExecution", "id": "done", "command": "sleep 9", "process_id": "43"]]), session: "s")
        XCTAssertEqual(store.active.values.map(\.processID), ["42"])
    }

    func testStructuredFileChanges() {
        let store = ActivityStore()
        let changes = [["path": "Sources/App.swift", "kind": "update", "diff": "- old\n+ new"]]
        store.ingest(record("event_msg", ["type": "item_started", "item": ["type": "FileChange", "id": "file", "changes": changes]]), session: "s")
        XCTAssertEqual(store.active.values.first?.body, "- old\n+ new")
        store.ingest(record("event_msg", ["type": "item_completed", "item": ["type": "FileChange", "id": "file", "changes": changes]]), session: "s")
        XCTAssertTrue(store.active.isEmpty)
    }
}

extension ActivityStoreTests {
    func testShortTaskRetainsActualFinalSnapshot() {
        let store = ActivityStore()
        let input = #"{"cmd":"printf hello"}"#
        store.ingest(record("response_item", ["type": "function_call", "name": "exec_command", "call_id": "c", "arguments": input]), session: "s")
        store.ingest(record("event_msg", ["type": "item_completed", "item": ["type": "CommandExecution", "id": "x", "command": "printf hello", "status": "completed", "aggregated_output": "hello"]]), session: "s")
        XCTAssertTrue(store.active.isEmpty)
        let completed = store.drainCompletions()
        XCTAssertEqual(completed.count, 1)
        XCTAssertEqual(completed.first?.activity.body, "printf hello")
        XCTAssertEqual(completed.first?.activity.output, "hello")
        XCTAssertEqual(completed.first?.outcome, .completed)
        XCTAssertTrue(store.drainCompletions().isEmpty)
    }

    func testPatchCompletionRetainsWhitespaceAndDiffStyle() {
        let store = ActivityStore()
        let input = "*** Begin Patch\n*** Add File: Example.swift\n+struct Example {\n+    let count = 42\n+}\n*** End Patch"
        store.ingest(record("response_item", ["type": "custom_tool_call", "name": "apply_patch", "call_id": "p", "input": input]), session: "s")
        store.ingest(record("response_item", ["type": "custom_tool_call_output", "call_id": "p", "output": "Success"]), session: "s")
        let completion = store.drainCompletions().first
        XCTAssertEqual(completion?.activity.body, "+struct Example {\n+    let count = 42\n+}")
        XCTAssertEqual(completion?.activity.isDiff, true)
    }

    func testRevealProgressAndUnicodeBoundary() {
        let plan = RevealPlan(from: 0, to: 100, start: 10, duration: 0.8)
        XCTAssertEqual(plan.position(at: 10), 0)
        XCTAssertEqual(plan.position(at: 10.4), 50, accuracy: 1)
        XCTAssertEqual(plan.position(at: 11), 100)
        let emoji = "a👩‍💻b" as NSString
        XCTAssertEqual(RevealPlan.safeBoundary(in: emoji, at: 2), 1)
        XCTAssertEqual(RevealPlan.commonPrefix("a👩‍💻x" as NSString, "a👩‍💻y" as NSString), 6)
    }
}

extension ActivityStoreTests {
    func testCompletedOnlyStructuredFileChangeIsVisible() {
        let store = ActivityStore()
        let changes = ["/workspace/Example.swift": ["type": "add", "content": "struct Example {\n    let value = 4\n}"]]
        store.ingest(record("event_msg", ["type": "item_completed", "item": ["type": "FileChange", "id": "x", "status": "completed", "changes": changes]]), session: "s")
        let completed = store.drainCompletions()
        XCTAssertEqual(completed.count, 1)
        XCTAssertEqual(completed.first?.activity.body, "struct Example {\n    let value = 4\n}")
        XCTAssertEqual(completed.first?.activity.isDiff, false)
    }

    func testLateStructuredCompletionDoesNotDuplicatePanel() {
        let store = ActivityStore()
        let input = "*** Begin Patch\n*** Add File: Example.swift\n+let value = 4\n*** End Patch"
        store.ingest(record("response_item", ["type": "custom_tool_call", "name": "apply_patch", "call_id": "p", "input": input]), session: "s")
        store.ingest(record("response_item", ["type": "custom_tool_call_output", "call_id": "p", "output": "Success"]), session: "s")
        XCTAssertEqual(store.drainCompletions().count, 1)
        let changes = ["/workspace/Example.swift": ["type": "add", "content": "let value = 4"]]
        store.ingest(record("event_msg", ["type": "item_completed", "item": ["type": "FileChange", "id": "x", "changes": changes]]), session: "s")
        XCTAssertTrue(store.drainCompletions().isEmpty)
    }
}

extension ActivityStoreTests {
    func testMonitorPublishesSameReadCompletion() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("session.jsonl")
        try Data().write(to: file)
        let delivered = expectation(description: "fast task final snapshot")
        let monitor = SessionMonitor(root: root) { batch in
            if let completion = batch.completed.first(where: { $0.activity.body == "echo PASSWORD=********" }) {
                XCTAssertTrue(batch.active.isEmpty)
                XCTAssertEqual(completion.activity.output, "PASSWORD=********")
                XCTAssertFalse(completion.activity.title.contains("monitor-fixture-91"))
                delivered.fulfill()
            }
        }
        var written = false
        monitor.onHealth = { ok, _ in
            guard ok, !written else { return }
            written = true
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            let timestamp = formatter.string(from: Date())
            let first = "{\"timestamp\":\"\(timestamp)\",\"type\":\"response_item\",\"payload\":{\"type\":\"function_call\",\"call_id\":\"run\",\"name\":\"exec_command\",\"arguments\":\"{\\\"cmd\\\":\\\"echo PASSWORD=monitor-fixture-91\\\"}\"}}\n"
            let second = "{\"timestamp\":\"\(timestamp)\",\"ordinal\":123456,\"type\":\"event_msg\",\"payload\":{\"type\":\"item_completed\",\"thread_id\":\"\(String(repeating: "x", count: 60))\",\"turn_id\":\"\(String(repeating: "y", count: 60))\",\"item\":{\"type\":\"CommandExecution\",\"id\":\"item\",\"command\":\"echo PASSWORD=monitor-fixture-91\",\"aggregated_output\":\"PASSWORD=monitor-fixture-91\",\"status\":\"completed\"}}}\n"
            try? Data((first + second).utf8).write(to: file)
        }
        monitor.start()
        wait(for: [delivered], timeout: 3)
        monitor.stop()
        XCTAssertTrue(try String(contentsOf: file, encoding: .utf8).contains("monitor-fixture-91"))
    }
}

extension ActivityStoreTests {
    func testTerminalCommandFamilies() {
        XCTAssertEqual(TerminalFamily.classify("cd app && swift test"), .test)
        XCTAssertEqual(TerminalFamily.classify("npm run build"), .build)
        XCTAssertEqual(TerminalFamily.classify("git -C project status --short"), .versionControl)
        XCTAssertEqual(TerminalFamily.classify("ssh developer@host"), .network)
        XCTAssertEqual(TerminalFamily.classify("printf 'git status; swift test'"), .shell)
        XCTAssertEqual(TerminalFamily.classify("cat > file <<'EOF'\ngit status\nEOF"), .shell)
    }
}

extension ActivityStoreTests {
    func testSessionMetadataProvidesRealProjectAndAgentIdentity() {
        let store = ActivityStore()
        let metadata: [String: Any] = ["id": "child-thread", "cwd": "/workspace/Atlas", "agent_nickname": "Indexer", "source": ["subagent": ["thread_spawn": ["parent_thread_id": "parent-thread"]]]]
        store.ingest(record("session_meta", metadata), session: "child")
        store.ingest(record("response_item", ["type": "function_call", "name": "exec_command", "call_id": "c", "arguments": #"{"cmd":"echo ready"}"#]), session: "child")
        let context = store.active.values.first?.context
        XCTAssertEqual(context?.project, "Atlas")
        XCTAssertEqual(context?.threadID, "child-thread")
        XCTAssertEqual(context?.agent, "Indexer")
        XCTAssertEqual(context?.parentThreadID, "parent-thread")
    }

    func testCompletionMetricsPreserveActualDurationAndExitCode() {
        let store = ActivityStore()
        store.ingest(record("event_msg", ["type": "item_completed", "item": ["type": "CommandExecution", "id": "done", "command": "swift test", "status": "failed", "exit_code": 1, "duration": ["secs": 2, "nanos": 500_000_000]]]), session: "s")
        let completion = store.drainCompletions().first
        XCTAssertEqual(completion?.outcome, .failed)
        XCTAssertEqual(completion?.duration, 2.5)
        XCTAssertEqual(completion?.activity.exitCode, 1)
        XCTAssertEqual(completion?.activity.observedStart, false)
    }

    func testCompletedOnlyUnknownDurationDoesNotInventZero() {
        let store = ActivityStore()
        let changes = ["/workspace/a.swift": ["type": "add", "content": "let a = 1"]]
        store.ingest(record("event_msg", ["type": "item_completed", "item": ["type": "FileChange", "id": "f", "changes": changes]]), session: "s")
        XCTAssertNil(store.drainCompletions().first?.duration)
    }

    func testHistoryIsBoundedAndDeduplicated() {
        let store = ActivityStore()
        var history = ActivityHistory(limit: 2)
        for index in 0..<3 {
            store.ingest(record("event_msg", ["type": "item_completed", "item": ["type": "CommandExecution", "id": "c\(index)", "command": "echo \(index)", "exit_code": 0]]), session: "s")
        }
        let completions = store.drainCompletions()
        history.record(completions)
        history.record(completions)
        XCTAssertEqual(history.entries.count, 2)
        XCTAssertEqual(Set(history.entries.map { $0.activity.id }).count, 2)
    }

    func testFocusAndGroupingRetainEveryPanel() {
        let screen = CGRect(x: 0, y: 0, width: 1000, height: 720)
        let requests = [LayoutRequest(id: "file", desired: CGSize(width: 390, height: 260), group: "g", affinity: "project"),
                        LayoutRequest(id: "test", desired: CGSize(width: 650, height: 340), group: "g", affinity: "project", focused: true),
                        LayoutRequest(id: "other", desired: CGSize(width: 340, height: 180), group: "h", affinity: "other")]
        let frames = PanelLayout.arrange(requests, screens: [screen], occupied: [])
        XCTAssertEqual(frames.count, requests.count)
        XCTAssertGreaterThan(frames["test"]!.width, frames["other"]!.width)
        for (id, frame) in frames {
            XCTAssertTrue(screen.contains(frame))
            for (otherID, other) in frames where id != otherID { XCTAssertFalse(frame.intersects(other)) }
        }
    }
}

extension ActivityStoreTests {
    func testShellFileInheritsLeadingWorkingDirectory() {
        let store = ActivityStore()
        store.ingest(record("session_meta", ["id": "thread", "cwd": "/workspace"]), session: "session")
        let input = #"text(await tools.exec_command({cmd:"cd Atlas && cat > Entry.swift <<'EOF'\nlet x = 1\nEOF"}))"#
        store.ingest(record("response_item", ["type": "custom_tool_call", "name": "exec", "call_id": "c", "input": input]), session: "session")
        let terminal = store.active.values.first { $0.kind == .terminal }
        let file = store.active.values.first { $0.kind == .file }
        XCTAssertEqual(terminal?.context.project, "Atlas")
        XCTAssertEqual(file?.context.project, "Atlas")
        XCTAssertEqual(terminal?.context.colorKey, file?.context.colorKey)
    }
}

extension ActivityStoreTests {
    func testHeredocInsideInterpreterSourceDoesNotCreateFalseFileTask() {
        let command = "python3 - <<'PY'\nexample = \"cat > fake.swift <<'EOF'\"\nsource = \"let x = 1\"\nEOF\nPY\ncat > Real.swift <<'SWIFT'\nlet value = 2\nSWIFT"
        XCTAssertEqual(shellFiles(command).map(\.title), ["Real.swift"])
        XCTAssertEqual(shellFiles(command).first?.body, "let value = 2")
    }

    func testTextualTerminalExitFailureKeepsActualExitCode() {
        let store = ActivityStore()
        store.ingest(record("response_item", ["type": "function_call", "name": "exec_command", "call_id": "c", "arguments": #"{"cmd":"exit 2"}"#]), session: "s")
        store.ingest(record("response_item", ["type": "function_call_output", "call_id": "c", "output": "Process exited with code 2\nOutput:\nfailed"]), session: "s")
        let completion = store.drainCompletions().first
        XCTAssertEqual(completion?.outcome, .failed)
        XCTAssertEqual(completion?.activity.exitCode, 2)
    }
}

extension ActivityStoreTests {
    func testProjectFromActualGitWorkingDirectory() {
        let root = ActivityContext(threadID: "s", workingDirectory: "/workspace")
        XCTAssertEqual(root.forCommand("git -C Atlas status").project, "Atlas")
        XCTAssertEqual(root.forCommand("cd 'Atlas App' && swift test").project, "Atlas App")
    }
}

extension ActivityStoreTests {
    func testConversationIndexUsesLatestRealThreadName() {
        let index = """
        {"id":"thread","thread_name":"原名称","updated_at":"2026-12-18T08:00:00.000Z"}
        {"id":"thread","thread_name":"当前对话","updated_at":"2026-12-18T08:01:00.000Z"}
        {"id":"thread","thread_name":"旧记录","updated_at":"2026-12-18T07:59:00.000Z"}
        {bad json
        """
        XCTAssertEqual(ConversationCatalog.decodeIndex(Data(index.utf8))["thread"], "当前对话")
    }

    func testConversationNamesFollowRenameAndParentAgent() {
        let store = ActivityStore()
        store.updateConversationNames(["parent": "开发工作台"])
        let metadata: [String: Any] = ["id": "child", "cwd": "/workspace", "agent_nickname": "Indexer", "source": ["subagent": ["thread_spawn": ["parent_thread_id": "parent"]]]]
        store.ingest(record("session_meta", metadata), session: "child")
        store.ingest(record("response_item", ["type": "function_call", "name": "exec_command", "call_id": "c", "arguments": #"{"cmd":"echo ready"}"#]), session: "child")
        XCTAssertEqual(store.active.values.first?.context.windowName, "开发工作台")
        store.updateConversationNames(["parent": "父会话新名称", "child": "索引工作任务"])
        XCTAssertEqual(store.active.values.first?.context.windowName, "索引工作任务")
        store.updateConversationNames(["parent": "父会话新名称", "child": "索引任务已重命名"])
        XCTAssertEqual(store.active.values.first?.context.windowName, "索引任务已重命名")
    }

    func testCompactWindowNameKeepsShortTitlesAndFirstFiveCharacters() {
        var context = ActivityContext(threadID: "s", conversationTitle: "主力")
        XCTAssertEqual(context.compactWindowName, "主力")
        context.conversationTitle = "开发工作台"
        XCTAssertEqual(context.compactWindowName, "开发工作台")
        context.conversationTitle = "下载并安装 Clash Verge"
        XCTAssertEqual(context.compactWindowName, "下载并安装....")
        XCTAssertEqual(context.windowName, "下载并安装 Clash Verge")
        context.conversationTitle = "👨‍👩‍👧‍👦编程任务处理"
        XCTAssertEqual(context.compactWindowName, "👨‍👩‍👧‍👦编程任务....")
    }

    func testConversationNameChangeUpdatesHistory() {
        let store = ActivityStore()
        store.updateConversationNames(["s": "原始名称"])
        store.ingest(record("session_meta", ["id": "s"]), session: "s")
        store.ingest(record("event_msg", ["type": "item_completed", "item": ["type": "CommandExecution", "id": "done", "command": "echo done", "status": "completed"]]), session: "s")
        var history = ActivityHistory()
        history.record(store.drainCompletions())
        XCTAssertEqual(history.entries.first?.activity.context.windowName, "原始名称")
        history.refreshConversationNames(["s": "最新名称"])
        XCTAssertEqual(history.entries.first?.activity.context.windowName, "最新名称")
    }
}

extension ActivityStoreTests {
    func testConversationCatalogRefreshesRenamedIndex() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let index = root.appendingPathComponent("session_index.jsonl")
        try Data("{\"id\":\"s\",\"thread_name\":\"会话初始名称\"}\n".utf8).write(to: index)
        let catalog = ConversationCatalog(home: root)
        XCTAssertEqual(catalog.refresh()?["s"], "会话初始名称")
        XCTAssertNil(catalog.refresh())
        try Data("{\"id\":\"s\",\"thread_name\":\"重命名后的会话\"}\n".utf8).write(to: index)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(1)], ofItemAtPath: index.path)
        XCTAssertEqual(catalog.refresh()?["s"], "重命名后的会话")
    }
}

extension ActivityStoreTests {
    func testSequentialTasksReusePersistentWindowUntilTurnEnds() {
        let now = Date()
        let turn = ActivityTurn(session: "s", id: "turn", rootID: "turn", began: now)
        var file = Activity(id: "file", session: "s", group: "g1", kind: .file, title: "App.swift", detail: "App.swift", body: "let value = 1", began: now)
        file.turn = turn
        var terminal = Activity(id: "test", session: "s", group: "g2", kind: .terminal, title: "swift test", detail: "", body: "swift test", began: now.addingTimeInterval(2))
        terminal.turn = turn
        var board = ActivityBoard()
        board.reconcile(active: [file], completed: [], turns: [turn], ended: [])
        let originalSlot = board.slots.values.first!.id
        let finished = ActivityCompletion(activity: file, outcome: .completed, finishedAt: now.addingTimeInterval(1))
        board.reconcile(active: [], completed: [finished], turns: [turn], ended: [])
        XCTAssertEqual(board.slots[originalSlot]?.completion, finished)
        XCTAssertEqual(board.slots[originalSlot]?.turnEnded, false)
        board.reconcile(active: [terminal], completed: [], turns: [turn], ended: [])
        XCTAssertEqual(board.slots.count, 1)
        XCTAssertEqual(board.slots[originalSlot]?.activity.id, "test")
        XCTAssertNil(board.slots[originalSlot]?.completion)
        let completed = ActivityCompletion(activity: terminal, outcome: .completed, finishedAt: now.addingTimeInterval(3))
        let boundary = ActivityTurnEnd(turn: turn, finishedAt: now.addingTimeInterval(4), outcome: .completed)
        board.reconcile(active: [], completed: [completed], turns: [], ended: [boundary])
        XCTAssertEqual(board.slots[originalSlot]?.turnEnded, true)
        board.release(slotID: originalSlot, activityID: "test")
        XCTAssertTrue(board.slots.isEmpty)
    }

    func testConfiguredLimitAndOverflowReuse() {
        let now = Date()
        let turn = ActivityTurn(session: "s", id: "turn", rootID: "turn", began: now)
        let activities = (0..<8).map { i -> Activity in
            var activity = Activity(id: "task-\(i)", session: "s", group: "g", kind: .terminal, title: "echo \(i)", detail: "", body: "echo \(i)", began: now.addingTimeInterval(Double(i)))
            activity.turn = turn
            return activity
        }
        var board = ActivityBoard()
        board.reconcile(active: activities, completed: [], turns: [turn], ended: [])
        XCTAssertEqual(board.capacity, 6)
        XCTAssertEqual(board.slots.count, 6)
        XCTAssertEqual(board.pendingCount, 2)
        let first = board.slots[0]!.activity
        let completion = ActivityCompletion(activity: first, outcome: .completed, finishedAt: now.addingTimeInterval(10))
        board.reconcile(active: Array(activities.dropFirst()), completed: [completion], turns: [turn], ended: [])
        XCTAssertEqual(board.slots[0]?.activity.id, "task-6")
        XCTAssertEqual(board.pendingCount, 1)
        board.setCapacity(3)
        board.reconcile(active: Array(activities.dropFirst()), completed: [], turns: [turn], ended: [])
        XCTAssertEqual(board.slots.count, 3)
        XCTAssertEqual(board.pendingCount, 4)
        board.setCapacity(6)
        board.reconcile(active: Array(activities.dropFirst()), completed: [], turns: [turn], ended: [])
        XCTAssertEqual(board.slots.count, 6)
        XCTAssertEqual(board.pendingCount, 1)
        board.setCapacity(20)
        XCTAssertEqual(board.capacity, ActivityBoard.maximumCapacity)
    }

    func testChildSlotWaitsForRootConversationTurn() {
        let root = ActivityTurn(session: "parent", id: "root", rootID: "root")
        let child = ActivityTurn(session: "child", id: "child-turn", rootID: "root")
        var activity = Activity(id: "child-work", session: "child", group: "g", kind: .file, title: "App.swift", detail: "", body: "let a = 1")
        activity.turn = child
        var board = ActivityBoard()
        board.reconcile(active: [activity], completed: [], turns: [root, child], ended: [])
        let finished = ActivityCompletion(activity: activity, outcome: .completed, finishedAt: Date())
        board.reconcile(active: [], completed: [finished], turns: [root], ended: [ActivityTurnEnd(turn: child, finishedAt: Date(), outcome: .completed)])
        XCTAssertEqual(board.slots.values.first?.turnEnded, false)
        board.reconcile(active: [], completed: [], turns: [], ended: [ActivityTurnEnd(turn: root, finishedAt: Date(), outcome: .completed)])
        XCTAssertEqual(board.slots.values.first?.turnEnded, true)
    }

    func testTurnEventsDoNotEndAtIndividualCommandCompletion() {
        let store = ActivityStore()
        store.ingest(record("event_msg", ["type": "task_started", "turn_id": "real-turn", "root_turn_id": "real-turn"]), session: "s")
        store.ingest(record("response_item", ["type": "function_call", "name": "exec_command", "call_id": "c", "arguments": #"{"cmd":"echo hello"}"#]), session: "s")
        store.ingest(record("event_msg", ["type": "item_completed", "turn_id": "real-turn", "item": ["type": "CommandExecution", "id": "item", "command": "echo hello", "status": "completed"]]), session: "s")
        XCTAssertTrue(store.active.isEmpty)
        XCTAssertEqual(store.runningTurns["s"]?.id, "real-turn")
        XCTAssertEqual(store.drainCompletions().first?.activity.turnKey, "real-turn")
        XCTAssertTrue(store.drainTurnEnds().isEmpty)
        store.ingest(record("event_msg", ["type": "task_complete", "turn_id": "real-turn", "root_turn_id": "real-turn"]), session: "s")
        XCTAssertTrue(store.runningTurns.isEmpty)
        XCTAssertEqual(store.drainTurnEnds().first?.turn.rootID, "real-turn")
        store.ingest(record("event_msg", ["type": "item_completed", "turn_id": "real-turn", "item": ["type": "CommandExecution", "id": "late-item", "command": "echo late", "status": "completed"]]), session: "s")
        XCTAssertTrue(store.runningTurns.isEmpty)
        XCTAssertTrue(store.active.isEmpty)
        XCTAssertTrue(store.drainCompletions().isEmpty)
    }

    func testAdaptiveLayoutKeepsEdgePriorityAndFitsDifferentContent() {
        let screen = CGRect(x: 0, y: 0, width: 1150, height: 760)
        let short = Activity(id: "short", session: "s", group: "g", kind: .terminal, title: "echo", detail: "", body: "echo ok")
        let long = Activity(id: "long", session: "s", group: "g", kind: .file, title: "App.swift", detail: "", body: String(repeating: "    let exampleValue = somethingLonger\n", count: 14))
        let shortSize = PanelLayout.size(for: short), longSize = PanelLayout.size(for: long)
        XCTAssertGreaterThan(longSize.height, shortSize.height)
        let frames = PanelLayout.arrange([LayoutRequest(id: "short", desired: shortSize), LayoutRequest(id: "long", desired: longSize)], screens: [screen], occupied: [])
        XCTAssertEqual(frames.count, 2)
        XCTAssertFalse(frames["short"]!.intersects(frames["long"]!))
        let first = frames["short"]!
        XCTAssertEqual(min(first.minX, first.minY, screen.maxX - first.maxX, screen.maxY - first.maxY), 6, accuracy: 0.1)
    }

    func testSixCompactWindowsPreferPrimaryDisplayEvenWhenSecondaryIsEmpty() {
        let primary = CGRect(x: 0, y: 0, width: 1344, height: 760)
        let secondary = CGRect(x: -1280, y: 0, width: 1280, height: 760)
        let activity = Activity(id: "source", session: "s", group: "g", kind: .file, title: "Example.swift", detail: "", body: String(repeating: "    let longVariableName = someExpressionThatRequiresMoreColumns\n", count: 30))
        let desired = PanelLayout.size(for: activity)
        XCTAssertEqual(desired.width, 448.5, accuracy: 0.01)
        XCTAssertEqual(desired.height, 235.75, accuracy: 0.01)

        let requests = (0..<6).map { LayoutRequest(id: "\($0)", desired: desired, group: "g") }
        let single = PanelLayout.arrange([requests[0]], screens: [primary, secondary], occupied: [primary])["0"]!
        let frames = PanelLayout.arrange(requests, screens: [primary, secondary], occupied: [primary])
        XCTAssertEqual(frames.count, 6)
        XCTAssertTrue(frames.values.allSatisfy { primary.contains($0) })
        XCTAssertTrue(frames.values.allSatisfy { $0.width < single.width && $0.height < single.height })
        let coveredArea = frames.values.reduce(CGFloat(0)) { $0 + $1.width * $1.height }
        XCTAssertLessThan(coveredArea / (primary.width * primary.height), 0.36)
        for (id, frame) in frames {
            for (otherID, other) in frames where id != otherID { XCTAssertFalse(frame.intersects(other)) }
        }
    }

    func testSecondaryDisplayUsedOnlyAfterPrimaryReachesCompactCapacity() {
        let primary = CGRect(x: 0, y: 0, width: 540, height: 300)
        let secondary = CGRect(x: 540, y: 0, width: 1280, height: 760)
        let requests = (0..<6).map { LayoutRequest(id: "\($0)", desired: CGSize(width: 390, height: 225)) }
        let frames = PanelLayout.arrange(requests, screens: [primary, secondary], occupied: [primary])
        XCTAssertEqual(frames.count, 6)
        XCTAssertEqual(frames.values.filter { primary.contains($0) }.count, 4)
        XCTAssertEqual(frames.values.filter { secondary.contains($0) }.count, 2)
        for (id, frame) in frames {
            for (otherID, other) in frames where id != otherID { XCTAssertFalse(frame.intersects(other)) }
        }
    }

    func testTaskTypeAndThreeWindowExpansionLimit() {
        var activity = Activity(id: "ssh", session: "s", group: "g", kind: .terminal, title: "ssh server", detail: "", body: "ssh server")
        XCTAssertEqual(activity.typeLabel, "SSH")
        XCTAssertEqual(TerminalFamily.displayName(for: "swift test"), "测试")
        XCTAssertEqual(TerminalFamily.displayName(for: "git status"), "Git")
        let short = PanelLayout.size(for: activity)
        XCTAssertEqual(PanelLayout.expandedSize(for: activity), short)
        activity.output = String(repeating: String(repeating: "x", count: 180) + "\n", count: 100)
        let base = PanelLayout.size(for: activity)
        let expanded = PanelLayout.expandedSize(for: activity)
        XCTAssertGreaterThan(expanded.width, base.width)
        XCTAssertGreaterThan(expanded.height, base.height)
        XCTAssertEqual(expanded.width * expanded.height, 3 * base.width * base.height, accuracy: 0.01)
    }

    func testGrowthOnlyRetiresOneCompletedWindowWhenItImprovesFit() {
        let screen = CGRect(x: 0, y: 0, width: 680, height: 450)
        let requests = [LayoutRequest(id: "growing", desired: CGSize(width: 480, height: 280), growing: true)] +
            (0..<5).map { LayoutRequest(id: "done-\($0)", desired: CGSize(width: 320, height: 160)) }
        let completed = (0..<5).map { "done-\($0)" }
        let before = PanelLayout.arrange(requests, screens: [screen], occupied: [])
        let plan = PanelLayout.arrangeForGrowth(requests, screens: [screen], occupied: [], completedIDs: completed)
        XCTAssertNotNil(plan.retiredID)
        XCTAssertEqual(plan.frames.count, 5)
        XCTAssertGreaterThan(plan.frames["growing"]!.width, before["growing"]!.width)
        XCTAssertGreaterThan(plan.frames["growing"]!.height, before["growing"]!.height)
        let remaining = requests.filter { $0.id != plan.retiredID }
        let second = PanelLayout.arrangeForGrowth(remaining, screens: [screen], occupied: [], completedIDs: completed.filter { $0 != plan.retiredID })
        XCTAssertNil(second.retiredID)
        XCTAssertEqual(second.frames["growing"]!.width, (screen.width - 12) * 0.48, accuracy: 0.01)
        XCTAssertEqual(second.frames["growing"]!.height, (screen.height - 12) * 0.48, accuracy: 0.01)
        let roomy = PanelLayout.arrangeForGrowth(requests, screens: [CGRect(x: 0, y: 0, width: 1600, height: 1000)], occupied: [], completedIDs: ["done-0"])
        XCTAssertNil(roomy.retiredID)
        var capped = requests
        capped[0].maximumArea = 480 * 280
        capped[0].previous = CGRect(x: 0, y: 0, width: 420, height: 320)
        XCTAssertNil(PanelLayout.arrangeForGrowth(capped, screens: [screen], occupied: [], completedIDs: ["done-0"]).retiredID)
    }

    func testEveryPanelRespectsHardWidthAndHeightLimit() {
        let screens = [CGRect(x: 0, y: 0, width: 1344, height: 760),
                       CGRect(x: 0, y: 0, width: 2560, height: 1440),
                       CGRect(x: 0, y: 0, width: 600, height: 1000)]
        for screen in screens {
            for request in [LayoutRequest(id: "wide", desired: CGSize(width: 3000, height: 2000), growing: true),
                            LayoutRequest(id: "wide", desired: CGSize(width: 3000, height: 2000), focused: true),
                            LayoutRequest(id: "wide", desired: CGSize(width: 3000, height: 2000))] {
                let frame = PanelLayout.arrange([request], screens: [screen], occupied: [screen])[request.id]!
                XCTAssertTrue(screen.contains(frame))
                XCTAssertLessThanOrEqual(frame.width, min(680, screen.width * 0.48))
                XCTAssertLessThanOrEqual(frame.height, min(420, screen.height * 0.48))
            }
        }
    }

    func testLongOutputReachesWidthCapWithoutRetiringCompletedPanel() {
        let screen = CGRect(x: 0, y: 0, width: 1344, height: 760)
        var task = Activity(id: "log", session: "s", group: "g", kind: .terminal, title: "build", detail: "", body: "yarn install")
        task.output = "warning " + String(repeating: "long diagnostic ", count: 100)
        let requested = PanelLayout.expandedSize(for: task)
        XCTAssertGreaterThan(requested.width, screen.width * 0.48)
        let requests = [LayoutRequest(id: task.id, desired: requested, growing: true),
                        LayoutRequest(id: "done", desired: CGSize(width: 330, height: 180))]
        let layout = PanelLayout.arrangeForGrowth(requests, screens: [screen], occupied: [screen], completedIDs: ["done"])
        XCTAssertNil(layout.retiredID)
        XCTAssertEqual(layout.frames.count, 2)
        XCTAssertEqual(layout.frames[task.id]!.width, (screen.width - 12) * 0.48, accuracy: 0.01)
        XCTAssertLessThanOrEqual(layout.frames[task.id]!.height, screen.height * 0.48)
    }

    func testRetiredCompletedSlotDoesNotReappearOrRemoveActiveTask() {
        let turn = ActivityTurn(session: "s", id: "turn", rootID: "turn")
        var first = Activity(id: "first", session: "s", group: "g", kind: .terminal, title: "echo", detail: "", body: "echo first")
        first.turn = turn
        var second = Activity(id: "second", session: "s", group: "g", kind: .terminal, title: "ssh", detail: "", body: "ssh server")
        second.turn = turn
        var board = ActivityBoard()
        board.reconcile(active: [first, second], completed: [], turns: [turn], ended: [])
        let firstID = board.slots.values.first(where: { $0.activity.id == first.id })!.id
        let secondID = board.slots.values.first(where: { $0.activity.id == second.id })!.id
        XCTAssertFalse(board.retireCompleted(slotID: secondID, activityID: second.id))
        let completion = ActivityCompletion(activity: first, outcome: .completed, finishedAt: Date())
        board.reconcile(active: [second], completed: [completion], turns: [turn], ended: [])
        XCTAssertTrue(board.retireCompleted(slotID: firstID, activityID: first.id))
        board.reconcile(active: [second], completed: [completion], turns: [turn], ended: [])
        XCTAssertEqual(board.slots.count, 1)
        XCTAssertEqual(board.slots[secondID]?.activity.id, second.id)
    }
}
