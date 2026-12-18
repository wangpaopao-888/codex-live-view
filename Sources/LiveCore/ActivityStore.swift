import Foundation

public final class ActivityStore {
    public private(set) var active: [String: Activity] = [:]
    public private(set) var runningTurns: [String: ActivityTurn] = [:]
    private var endedTurns: [ActivityTurnEnd] = []
    private var endedTurnIDs = Set<String>()
    private var children: [String: [String]] = [:]
    private var continuations: [String: [String]] = [:]
    private var groupTerminals: [String: [String]] = [:]
    private var processed = Set<String>()
    private var completed: [ActivityCompletion] = []
    private var awaitingItems: [ActivityCompletion] = []
    private var eventTime = Date()
    private var contexts: [String: ActivityContext] = [:]
    private var conversationNames: [String: String] = [:]
    private let timestampParser: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    public init() {}

    public func updateConversationNames(_ names: [String: String]) {
        conversationNames = names
        for key in Array(contexts.keys) { contexts[key] = contexts[key]?.withConversationNames(names) }
        for id in Array(active.keys) {
            guard var activity = active[id] else { continue }
            activity.context = activity.context.withConversationNames(names)
            active[id] = activity
        }
    }

    public func drainTurnEnds() -> [ActivityTurnEnd] {
        defer { endedTurns.removeAll(keepingCapacity: true) }
        return endedTurns
    }

    public func drainCompletions() -> [ActivityCompletion] {
        defer { completed.removeAll(keepingCapacity: true) }
        return completed
    }

    public func forget(session: String) {
        reset(session: session)
        contexts.removeValue(forKey: session)
    }

    public func reset(session: String, outcome: ActivityOutcome = .cancelled, at date: Date = Date()) {
        finishTurn(session: session, payload: [:], outcome: outcome, at: date)
    }

    private func resetActivities(session: String, outcome: ActivityOutcome, at date: Date) {
        eventTime = date
        for id in active.values.filter({ $0.session == session }).map(\.id) { end(id, outcome: outcome) }
        continuations = continuations.filter { !$0.key.hasPrefix(session + ":") }
        processed = processed.filter { !$0.hasPrefix(session + ":") }
        groupTerminals = groupTerminals.filter { !$0.key.hasPrefix(session + ":") }
    }

    @discardableResult
    public func ingest(_ line: Data, session: String) -> Bool {
        guard let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { return false }
        let previous = active
        let payload = asDictionary(object["payload"])
        let type = string(payload["type"])
        let call = stringID(payload["call_id"]) ?? stringID(payload["id"]) ?? ""
        let group = session + ":" + call
        let time = timestampParser.date(from: string(object["timestamp"])) ?? Date()
        eventTime = time
        awaitingItems.removeAll { eventTime.timeIntervalSince($0.finishedAt) > 3 }

        switch string(object["type"]) {
        case "session_meta", "turn_context":
            let metadata = string(object["type"]) == "session_meta"
            updateContext(payload, session: session, metadata: metadata)
            if !metadata { observeTurn(session: session, payload: payload, at: time) }
        case "response_item":
            switch type {
            case "function_call", "custom_tool_call":
                guard !call.isEmpty, processed.insert(group).inserted else { break }
                let name = string(payload["name"])
                let input = string(payload["input"])
                let rawArgument = string(payload["arguments"])
                let args = (try? JSONSerialization.jsonObject(with: Data(rawArgument.utf8))) as? [String: Any] ?? [:]
                switch name {
                case "exec":
                    begin(wrapperOperations(input.isEmpty ? rawArgument : input), group: group, session: session, time: time)
                    identifyPolls(input, group: group, session: session)
                case "exec_command", "shell", "shell_command":
                    let command = string(args["cmd"] ?? args["command"])
                    if !command.isEmpty {
                        begin([commandOperation(command, cwd: string(args["workdir"]))] + shellFiles(command), group: group, session: session, time: time)
                    }
                case "apply_patch":
                    begin(patches(input.isEmpty ? string(args["patch"]) : input), group: group, session: session, time: time)
                case "write_stdin":
                    if let identifier = stringID(args["session_id"]) { link(group: group, process: identifier, session: session) }
                case "wait":
                    if let identifier = stringID(args["cell_id"]) { link(group: group, process: identifier, session: session) }
                default: break
                }
            case "function_call_output", "custom_tool_call_output":
                completeGroup(group, session: session, rawOutput: payload["output"])
            default: break
            }
        case "event_msg":
            switch type {
            case "task_started", "turn_started":
                observeTurn(session: session, payload: payload, at: time)
            case "item_started", "item_completed":
                if let turnID = stringID(payload["turn_id"]), endedTurnIDs.contains(turnID) { break }
                observeTurn(session: session, payload: payload, at: time, startsNew: false)
                let item = asDictionary(payload["item"])
                handleItem(item, session: session, completed: type == "item_completed", time: time)
            case "task_complete", "turn_complete":
                finishTurn(session: session, payload: payload, outcome: .completed, at: time)
            case "turn_aborted", "session_end":
                finishTurn(session: session, payload: payload, outcome: .cancelled, at: time)
            case "exec_command_begin":
                let id = session + ":" + call
                let cmd = payload["command"] as? [String]
                let command = cmd.map { $0.joined(separator: " ") } ?? string(payload["command"])
                if !command.isEmpty, active[id] == nil { start(commandOperation(command, cwd: string(payload["cwd"])), id: id, group: group, session: session, time: time) }
            case "exec_command_output_delta", "command_execution_output_delta":
                appendOutput(string(payload["chunk"] ?? payload["delta"]), id: session + ":" + call)
            case "exec_command_end", "patch_apply_end":
                let outcome = outcomeFor(payload)
                applyMetrics(payload, to: session + ":" + call)
                appendOutput(string(payload["aggregated_output"] ?? payload["output"]), id: session + ":" + call)
                end(session + ":" + call, outcome: outcome)
                endGroup(group, outcome: outcome)
            default: break
            }
        default:
            // Accept structured CLI JSON events as well as desktop rollout records.
            let item = asDictionary(object["item"])
            switch string(object["type"]) {
            case "item.started", "item.updated", "item.completed":
                handleItem(item, session: session, completed: string(object["type"]) == "item.completed", time: time)
            case "turn.started": observeTurn(session: session, payload: object, at: time)
            case "turn.completed": finishTurn(session: session, payload: object, outcome: .completed, at: time)
            case "turn.failed": finishTurn(session: session, payload: object, outcome: .failed, at: time)
            default: break
            }
        }
        if processed.count > 8_192 { processed.removeAll(keepingCapacity: true) }
        return active != previous
    }

    private func observeTurn(session: String, payload: [String: Any], at date: Date, startsNew: Bool = true) {
        guard let id = stringID(payload["turn_id"]), !endedTurnIDs.contains(id) else { return }
        let previous = runningTurns[session]
        if let previous, previous.id == id {
            if let rootID = stringID(payload["root_turn_id"]), previous.rootID != rootID {
                let updated = ActivityTurn(session: session, id: id, rootID: rootID, began: previous.began)
                runningTurns[session] = updated
                for key in active.values.filter({ $0.session == session }).map(\.id) { active[key]?.turn = updated }
            }
            return
        }
        if let previous, !previous.inferred {
            guard startsNew else { return }
            endedTurns.append(ActivityTurnEnd(turn: previous, finishedAt: date, outcome: .cancelled))
            endedTurnIDs.insert(previous.id)
            resetActivities(session: session, outcome: .cancelled, at: date)
        }
        let turn = ActivityTurn(session: session, id: id, rootID: stringID(payload["root_turn_id"]) ?? id, began: date)
        runningTurns[session] = turn
        if previous?.inferred == true {
            for key in active.values.filter({ $0.session == session }).map(\.id) { active[key]?.turn = turn }
        }
    }

    private func finishTurn(session: String, payload: [String: Any], outcome: ActivityOutcome, at date: Date) {
        let previous = runningTurns[session]
        let id = stringID(payload["turn_id"])
        if let id { endedTurnIDs.insert(id) }
        if endedTurnIDs.count > 8_192 { endedTurnIDs = id.map { Set([$0]) } ?? [] }
        if let previous, !previous.inferred, let id, previous.id != id {
            let old = ActivityTurn(session: session, id: id, rootID: stringID(payload["root_turn_id"]) ?? id, began: date)
            endedTurns.append(ActivityTurnEnd(turn: old, finishedAt: date, outcome: outcome))
            return
        }
        if let previous { endedTurnIDs.insert(previous.id) }
        resetActivities(session: session, outcome: outcome, at: date)
        runningTurns.removeValue(forKey: session)
        if let previous {
            endedTurns.append(ActivityTurnEnd(turn: previous, finishedAt: date, outcome: outcome))
        }
        if let id, previous == nil || previous?.inferred == true {
            let turn = ActivityTurn(session: session, id: id, rootID: stringID(payload["root_turn_id"]) ?? id, began: previous?.began ?? date)
            endedTurns.append(ActivityTurnEnd(turn: turn, finishedAt: date, outcome: outcome))
        }
    }

    private func begin(_ operations: [Operation], group: String, session: String, time: Date) {
        var terminal: String?
        for (index, operation) in operations.enumerated() {
            let id = group + ":\(index)"
            start(operation, id: id, group: group, session: session, time: time)
            if operation.kind == .terminal {
                terminal = id
                groupTerminals[group, default: []].append(id)
            }
            else if let terminal {
                children[terminal, default: []].append(id)
                if let parent = active[terminal] { active[id]?.context = parent.context.forFile(operation.detail) }
            }
        }
    }

    private func updateContext(_ payload: [String: Any], session: String, metadata: Bool) {
        var context = contexts[session] ?? .fallback(session: session)
        if metadata {
            let spawn = asDictionary(asDictionary(asDictionary(payload["source"])["subagent"])["thread_spawn"])
            context.threadID = stringID(payload["id"]) ?? stringID(payload["session_id"]) ?? context.threadID
            context.parentThreadID = stringID(spawn["parent_thread_id"])
            let nickname = string(payload["agent_nickname"] ?? spawn["agent_nickname"])
            let role = string(spawn["agent_role"])
            if !nickname.isEmpty { context.agent = nickname }
            else if !role.isEmpty { context.agent = role }
            else if context.parentThreadID != nil { context.agent = "Agent" }
        }
        if let cwd = payload["cwd"] as? String, !cwd.isEmpty { context = context.withWorkingDirectory(cwd) }
        context = context.withConversationNames(conversationNames)
        contexts[session] = context
        for id in active.values.filter({ $0.session == session }).map(\.id) {
            if let activity = active[id], !activity.context.workingDirectory.isEmpty {
                active[id]?.context = context.withWorkingDirectory(activity.context.workingDirectory)
            } else { active[id]?.context = context }
        }
    }

    private func start(_ operation: Operation, id: String, group: String, session: String, time: Date) {
        var context = contexts[session] ?? .fallback(session: session)
        if operation.kind == .terminal {
            if !operation.detail.isEmpty { context = context.withWorkingDirectory(operation.detail) }
            context = context.forCommand(operation.body)
        } else { context = context.forFile(operation.detail) }
        context = context.withConversationNames(conversationNames)
        if runningTurns[session] == nil {
            let inferredID = session + ":inferred:" + String(Int(time.timeIntervalSince1970 * 1000))
            runningTurns[session] = ActivityTurn(session: session, id: inferredID, rootID: inferredID, began: time, inferred: true)
        }
        active[id] = Activity(id: id, session: session, group: group, kind: operation.kind,
                              title: operation.title, detail: operation.detail, body: operation.body, began: time, isDiff: operation.isDiff, context: context)
        active[id]?.turn = runningTurns[session]
    }

    private func applyMetrics(_ payload: [String: Any], to id: String) {
        guard var activity = active[id] else { return }
        if let exit = (payload["exit_code"] ?? payload["exitCode"]) as? NSNumber { activity.exitCode = exit.intValue }
        if let durationMS = (payload["duration_ms"] ?? payload["durationMs"]) as? NSNumber {
            activity.measuredDuration = max(0, durationMS.doubleValue / 1000)
        } else if let duration = payload["duration"] as? [String: Any], let seconds = duration["secs"] as? NSNumber {
            activity.measuredDuration = max(0, seconds.doubleValue + ((duration["nanos"] as? NSNumber)?.doubleValue ?? 0) / 1_000_000_000)
        }
        if let cwd = payload["cwd"] as? String, !cwd.isEmpty, activity.kind == .terminal {
            activity.context = activity.context.withWorkingDirectory(cwd).forCommand(activity.body)
            activity.detail = cwd
        }
        active[id] = activity
    }

    private func end(_ id: String, outcome: ActivityOutcome = .completed, awaitsItem: Bool = false) {
        if let activity = active.removeValue(forKey: id) {
            let completion = ActivityCompletion(activity: activity, outcome: outcome, finishedAt: eventTime)
            completed.append(completion)
            if awaitsItem {
                awaitingItems.append(completion)
                if awaitingItems.count > 256 { awaitingItems.removeFirst(awaitingItems.count - 256) }
            }
        }
        for child in children.removeValue(forKey: id) ?? [] { end(child, outcome: outcome, awaitsItem: awaitsItem) }
        for key in Array(continuations.keys) {
            continuations[key]?.removeAll { $0 == id }
            if continuations[key]?.isEmpty == true { continuations.removeValue(forKey: key) }
        }
    }

    private func endGroup(_ group: String, outcome: ActivityOutcome = .completed) {
        for id in active.values.filter({ $0.group == group }).map(\.id) { end(id, outcome: outcome) }
    }

    private func outcomeFor(_ payload: [String: Any]) -> ActivityOutcome {
        let status = string(payload["status"]).lowercased()
        if status == "cancelled" || status == "canceled" || status == "aborted" { return .cancelled }
        if status == "failed" || (((payload["exit_code"] ?? payload["exitCode"]) as? NSNumber)?.intValue ?? 0) != 0 { return .failed }
        return .completed
    }

    private func appendOutput(_ output: String, id: String) {
        guard !output.isEmpty, var activity = active[id] else { return }
        activity.output = String((activity.output + output).suffix(48_000))
        active[id] = activity
    }

    private func link(group: String, process: String, session: String) {
        let existing = active.values.filter { $0.session == session && $0.processID == process }.map(\.id)
        for id in existing where !(continuations[group] ?? []).contains(id) {
            continuations[group, default: []].append(id)
            active[id]?.awaitingFeedback = false
        }
    }

    private func identifyPolls(_ source: String, group: String, session: String) {
        let pattern = #"tools\.write_stdin\s*\(\s*\{\s*["']?session_id["']?\s*:\s*["']?([0-9]+)"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return }
        for match in matches(regex, source) { link(group: group, process: capture(match, 1, source), session: session) }
    }

    private func outputText(_ output: Any?) -> String {
        if let text = output as? String { return text }
        if let items = output as? [[String: Any]] { return items.compactMap { $0["text"] as? String }.joined(separator: "\n") }
        return ""
    }

    private func processIdentifier(_ output: String) -> String? {
        let pattern = #"(?:Process running with session ID\s+|Script running with cell ID\s+)([A-Za-z0-9_:-]+)"#
        guard let regex = try? NSRegularExpression(pattern: pattern), let match = matches(regex, output).first else { return nil }
        return capture(match, 1, output)
    }

    private func commandResults(_ raw: Any?) -> [[String: Any]] {
        let texts = (raw as? [[String: Any]])?.compactMap { $0["text"] as? String } ?? (raw as? String).map { [$0] } ?? []
        var results: [[String: Any]] = []
        func collect(_ object: Any) {
            if let array = object as? [Any] { array.forEach(collect) }
            else if let dictionary = object as? [String: Any] {
                if dictionary["output"] != nil && (dictionary["session_id"] != nil || dictionary["exit_code"] != nil) { results.append(dictionary) }
                else if let value = dictionary["value"] { collect(value) }
            }
        }
        for text in texts {
            if let json = try? JSONSerialization.jsonObject(with: Data(text.utf8)) { collect(json) }
        }
        return results
    }

    private func hold(_ id: String, process: String, output: String) {
        guard var activity = active[id] else { return }
        activity.processID = process
        activity.awaitingFeedback = true
        active[id] = activity
        appendOutput(output, id: id)
    }

    private func completeGroup(_ group: String, session: String, rawOutput: Any?) {
        let original = groupTerminals.removeValue(forKey: group) ?? []
        let linked = continuations.removeValue(forKey: group) ?? []
        let live = original.filter { active[$0] != nil }
        let targets = live + linked.filter { !live.contains($0) }
        let output = outputText(rawOutput)
        let results = commandResults(rawOutput)
        var retained = Set<String>()
        if !results.isEmpty {
            // Ordered batch responses correspond to the original command calls; completed items may already be gone.
            let ordered = original.count == results.count ? original : targets
            if ordered.count == results.count {
                for (id, result) in zip(ordered, results) {
                    if let process = stringID(result["session_id"]), active[id] != nil {
                        hold(id, process: process, output: string(result["output"]))
                        retained.insert(id)
                    } else if active[id] != nil {
                        appendOutput(string(result["output"]), id: id)
                        applyMetrics(result, to: id)
                        end(id, outcome: outcomeFor(result), awaitsItem: true)
                    }
                }
            } else if targets.count == 1, let id = targets.first,
                      let result = results.first(where: { stringID($0["session_id"]) != nil }),
                      let process = stringID(result["session_id"]), linked.contains(id) || original.count == 1 {
                hold(id, process: process, output: string(result["output"]))
                retained.insert(id)
            }
        } else if let process = processIdentifier(output) {
            if output.contains("Script running with cell ID") || targets.count == 1 {
                for id in targets { hold(id, process: process, output: output); retained.insert(id) }
            }
        }
        if results.isEmpty, targets.count == 1, let id = targets.first, !retained.contains(id) {
            appendOutput(output, id: id)
            let prefix = output.components(separatedBy: "\n").prefix(10).joined(separator: "\n")
            if let regex = try? NSRegularExpression(pattern: #"(?im)^\s*(?:Process exited with code|Exit code:)\s*(-?\d+)\b"#),
               let match = matches(regex, prefix).first, let code = Int(capture(match, 1, prefix)) {
                active[id]?.exitCode = code
                end(id, outcome: code == 0 ? .completed : .failed, awaitsItem: true)
            }
        }
        for id in targets where !retained.contains(id) { end(id, awaitsItem: true) }
        for activity in active.values.filter({ $0.group == group && $0.kind == .file }) {
            if !children.contains(where: { retained.contains($0.key) && $0.value.contains(activity.id) }) { end(activity.id, awaitsItem: true) }
        }
    }

    private func fileChanges(_ value: Any?) -> [(String, [String: Any])] {
        if let entries = value as? [[String: Any]] {
            return entries.compactMap { item in
                guard let path = item["path"] as? String else { return nil }
                return (path, item)
            }
        }
        return asDictionary(value).sorted { $0.key < $1.key }.map { ($0.key, asDictionary($0.value)) }
    }

    private func samePath(_ left: String, _ right: String) -> Bool {
        left == right || (!left.hasPrefix("/") && right.hasSuffix("/" + left)) || (!right.hasPrefix("/") && left.hasSuffix("/" + right))
    }

    private func consumeAwaitingItem(session: String, kind: ActivityKind, matches: (Activity) -> Bool) -> Bool {
        guard let index = awaitingItems.firstIndex(where: { $0.activity.session == session && $0.activity.kind == kind && matches($0.activity) }) else { return false }
        awaitingItems.remove(at: index)
        return true
    }

    private func fileOperation(path: String, change: [String: Any]) -> Operation {
        let diff = change["unified_diff"] ?? change["diff"]
        return Operation(kind: .file, title: (path as NSString).lastPathComponent, detail: path,
                         body: limited(string(diff ?? change["content"])), isDiff: diff != nil)
    }

    private func handleItem(_ item: [String: Any], session: String, completed: Bool, time: Date) {
        let type = string(item["type"]).lowercased().replacingOccurrences(of: "_", with: "")
        guard let rawID = stringID(item["id"]) else { return }
        let id = session + ":" + rawID
        let group = id
        if type == "commandexecution" {
            let command = unwrapCommand(string(item["command"]))
            let output = string(item["aggregated_output"] ?? item["aggregatedOutput"])
            let process = stringID(item["process_id"] ?? item["processId"])
            func matchesCommand(_ activity: Activity) -> Bool {
                activity.id == id || (process != nil && process == activity.processID) ||
                (!command.isEmpty && (activity.body == command || activity.body.hasPrefix(String(command.prefix(120))) || command.hasPrefix(String(activity.body.prefix(120)))))
            }
            let matching = active.values.filter { $0.session == session && $0.kind == .terminal && matchesCommand($0) }
                .sorted { $0.began < $1.began }.first
            if completed {
                if let matching {
                    if !output.isEmpty { active[matching.id]?.output = limited(output) }
                    applyMetrics(item, to: matching.id)
                    end(matching.id, outcome: outcomeFor(item))
                } else if !command.isEmpty, !consumeAwaitingItem(session: session, kind: .terminal, matches: matchesCommand) {
                    // Dynamically constructed tool arguments may only become available in the actual completion item.
                    start(commandOperation(command, cwd: string(item["cwd"])), id: id, group: group, session: session, time: time)
                    active[id]?.output = limited(output)
                    active[id]?.observedStart = false
                    applyMetrics(item, to: id)
                    end(id, outcome: outcomeFor(item))
                }
            } else if let matching {
                if !output.isEmpty { active[matching.id]?.output = limited(output) }
                active[matching.id]?.processID = process
                applyMetrics(item, to: matching.id)
            } else if !command.isEmpty {
                start(commandOperation(command, cwd: string(item["cwd"])), id: id, group: group, session: session, time: time)
                active[id]?.output = limited(output)
                active[id]?.processID = process
                applyMetrics(item, to: id)
            }
        } else if type == "filechange" {
            let changes = fileChanges(item["changes"])
            for (index, entry) in changes.enumerated() {
                let (path, change) = entry
                let operation = fileOperation(path: path, change: change)
                let activityID = group + ":\(index)"
                let existing = active.values.first { $0.session == session && $0.kind == .file && samePath($0.detail, path) }
                if completed {
                    if let existing {
                        if existing.body.isEmpty { active[existing.id]?.body = operation.body }
                        applyMetrics(item, to: existing.id)
                        end(existing.id, outcome: outcomeFor(item))
                    } else if !consumeAwaitingItem(session: session, kind: .file, matches: { samePath($0.detail, path) }) {
                        start(operation, id: activityID, group: group, session: session, time: time)
                        active[activityID]?.observedStart = false
                        applyMetrics(item, to: activityID)
                        end(activityID, outcome: outcomeFor(item))
                    }
                } else if let existing {
                    if !operation.body.isEmpty { active[existing.id]?.body = operation.body }
                } else {
                    start(operation, id: activityID, group: group, session: session, time: time)
                }
            }
            if completed { endGroup(group, outcome: outcomeFor(item)) }
        }
    }
}
