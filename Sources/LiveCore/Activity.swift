import Foundation

public enum ActivityKind: String, Sendable {
    case terminal, file
}

public struct Activity: Equatable, Sendable, Identifiable {
    public let id: String
    public let session: String
    public let group: String
    public let kind: ActivityKind
    public var title: String
    public var detail: String
    public var body: String
    public var output: String = ""
    public var began: Date = Date()
    public var processID: String?
    public var awaitingFeedback = false
    public var isDiff: Bool = false
    public var context: ActivityContext
    public var measuredDuration: TimeInterval?
    public var exitCode: Int?
    public var observedStart = true
    public var turn: ActivityTurn?
    public var turnKey: String { turn?.rootID ?? session }
    public var typeLabel: String { kind == .file ? "代码" : TerminalFamily.displayName(for: body) }

    public func statusLabel(outcome: ActivityOutcome? = nil) -> String {
        switch outcome {
        case .completed: return kind == .file ? "编辑结束" : "运行结束"
        case .failed: return kind == .file ? "编辑失败" : "运行失败"
        case .cancelled: return "已中止"
        case nil:
            if awaitingFeedback { return "等待反馈" }
            return kind == .file ? "编辑中" : "运行中"
        }
    }

    public init(id: String, session: String, group: String, kind: ActivityKind,
                title: String, detail: String, body: String, began: Date = Date(), isDiff: Bool = false, context: ActivityContext? = nil) {
        self.id = id
        self.session = session
        self.group = group
        self.kind = kind
        self.title = title
        self.detail = detail
        self.body = body
        self.began = began
        self.isDiff = isDiff
        self.context = context ?? .fallback(session: session)
    }
}

struct Operation {
    let kind: ActivityKind
    let title: String
    let detail: String
    let body: String
    var isDiff: Bool = false
}

public enum ActivityOutcome: String, Sendable {
    case completed, failed, cancelled
}

public struct ActivityCompletion: Equatable, Sendable {
    public let activity: Activity
    public let outcome: ActivityOutcome
    public let finishedAt: Date
    public var duration: TimeInterval? {
        if let measured = activity.measuredDuration { return measured }
        return activity.observedStart ? max(0, finishedAt.timeIntervalSince(activity.began)) : nil
    }
}

public struct ActivityBatch: Sendable {
    public let active: [Activity]
    public let completed: [ActivityCompletion]
    public let recentHistory: [ActivityCompletion]
    public let conversationNames: [String: String]?
    public let turns: [ActivityTurn]
    public let endedTurns: [ActivityTurnEnd]
}

private let toolPattern = try! NSRegularExpression(pattern: #"\btools\.(exec_command|apply_patch|write_stdin)\s*\("#)
private let patchPattern = try! NSRegularExpression(pattern: #"(?m)^\*\*\* (?:Add|Update|Delete) File: (.+)$"#)
private let heredocPattern = try! NSRegularExpression(pattern: #"(?m)(?:^|[;&]\s*)\s*(?:cat\s+>\s*|tee\s+)(["']?[^\s<>"']+["']?)\s+<<-?\s*['"]?([A-Za-z_][A-Za-z0-9_]*)['"]?[^\n]*\n"#)

func matches(_ regex: NSRegularExpression, _ value: String) -> [NSTextCheckingResult] {
    regex.matches(in: value, range: NSRange(value.startIndex..., in: value))
}

func capture(_ match: NSTextCheckingResult, _ index: Int, _ value: String) -> String {
    guard let range = Range(match.range(at: index), in: value) else { return "" }
    return String(value[range])
}

func limited(_ value: String, _ count: Int = 48_000) -> String {
    value.count <= count ? value : String(value.prefix(count)) + "\n…"
}

// Read quoted JavaScript/argument literals without executing any tool code.
func quotedLiteral(_ text: Substring) -> (value: String, remaining: Substring)? {
    var rest = text.drop(while: { $0.isWhitespace })
    guard let quote = rest.first, ["\"", "'", "`"].contains(quote) else { return nil }
    rest = rest.dropFirst()
    var result = ""
    while let char = rest.first {
        rest = rest.dropFirst()
        if char == quote { return (result, rest) }
        if char == "\\", let next = rest.first {
            rest = rest.dropFirst()
            switch next {
            case "n": result.append("\n")
            case "r": result.append("\r")
            case "t": result.append("\t")
            case "b": result.append("\u{0008}")
            case "f": result.append("\u{000C}")
            case "u":
                let digits = rest.prefix(4)
                if let value = UInt32(digits, radix: 16), let scalar = UnicodeScalar(value), digits.count == 4 {
                    result.unicodeScalars.append(scalar)
                    rest = rest.dropFirst(4)
                } else { result.append("\\u") }
            case "\\", "\"", "'", "`", "$": result.append(next)
            default: result.append("\\"); result.append(next)
            }
        } else { result.append(char) }
    }
    return nil
}

func argumentLiteral(_ source: Substring, field: String) -> String? {
    let trimmed = source.drop(while: { $0.isWhitespace })
    if let literal = quotedLiteral(trimmed) { return literal.value }
    guard trimmed.first == "{" else { return nil }
    let nearby = String(trimmed.prefix(600))
    let pattern = #"(?:^|[,{])\s*["']?"# + NSRegularExpression.escapedPattern(for: field) + #"["']?\s*:\s*"#
    guard let regex = try? NSRegularExpression(pattern: pattern),
          let hit = matches(regex, nearby).first,
          let range = Range(hit.range, in: nearby) else { return nil }
    let offset = nearby.distance(from: nearby.startIndex, to: range.upperBound)
    return quotedLiteral(trimmed.dropFirst(offset))?.value
}

func patches(_ patch: String) -> [Operation] {
    let hits = matches(patchPattern, patch)
    return hits.enumerated().compactMap { index, hit in
        guard let range = Range(hit.range, in: patch) else { return nil }
        let path = capture(hit, 1, patch).trimmingCharacters(in: .whitespacesAndNewlines)
        let end = index + 1 < hits.count ? Range(hits[index + 1].range, in: patch)!.lowerBound : patch.endIndex
        let body = patch[range.upperBound..<end].trimmingCharacters(in: .newlines)
            .replacingOccurrences(of: "\n*** End Patch", with: "")
        return Operation(kind: .file, title: (path as NSString).lastPathComponent, detail: path, body: limited(body), isDiff: true)
    }
}

func commandOperation(_ command: String, cwd: String = "") -> Operation {
    let firstLine = command.split(separator: "\n", maxSplits: 1).first.map(String.init) ?? command
    let title = firstLine.trimmingCharacters(in: .whitespaces).prefix(100)
    return Operation(kind: .terminal, title: String(title), detail: cwd, body: limited(command))
}

/// Locate valid top-level heredoc operators and skip every heredoc body, even when the
/// shell is feeding Python or another interpreter. Code inside such bodies is not a shell action.
private func heredocDelimiters(in line: String) -> [(name: String, stripTabs: Bool)] {
    var results: [(String, Bool)] = []
    var index = line.startIndex
    var quote: Character?
    while index < line.endIndex {
        let char = line[index]
        if char == "\\", quote != "'" {
            index = line.index(after: index)
            if index < line.endIndex { index = line.index(after: index) }
            continue
        }
        if let active = quote {
            if char == active { quote = nil }
        } else if char == "'" || char == "\"" || char == "`" { quote = char }
        else if line[index...].hasPrefix("<<<") {
            index = line.index(index, offsetBy: 3)
            continue
        } else if line[index...].hasPrefix("<<") {
            var rest = line[line.index(index, offsetBy: 2)...]
            let stripTabs = rest.first == "-"
            if stripTabs { rest = rest.dropFirst() }
            rest = rest.drop(while: { $0.isWhitespace })
            if let quoted = quotedLiteral(rest), !quoted.value.isEmpty {
                results.append((quoted.value, stripTabs))
                index = quoted.remaining.startIndex
                continue
            }
            let delimiter = rest.prefix(while: { !$0.isWhitespace && !";&|<>()".contains($0) })
            if !delimiter.isEmpty {
                results.append((String(delimiter), stripTabs))
                index = delimiter.endIndex
                continue
            }
        }
        index = line.index(after: index)
    }
    return results
}

func shellFiles(_ command: String) -> [Operation] {
    let lines = command.components(separatedBy: "\n")
    var index = 0
    var operations: [Operation] = []
    while index < lines.count {
        let header = lines[index]
        index += 1
        let delimiters = heredocDelimiters(in: header)
        guard !delimiters.isEmpty else { continue }
        let searchable = header + "\n"
        let writers = matches(heredocPattern, searchable)
        for delimiter in delimiters {
            let start = index
            while index < lines.count {
                let candidate = delimiter.stripTabs ? String(lines[index].drop(while: { $0 == "\t" })) : lines[index]
                if candidate == delimiter.name { break }
                index += 1
            }
            guard index < lines.count else { break }
            if let writer = writers.first(where: { capture($0, 2, searchable) == delimiter.name }) {
                let path = capture(writer, 1, searchable).trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
                let body = lines[start..<index].map { delimiter.stripTabs ? String($0.drop(while: { $0 == "\t" })) : $0 }.joined(separator: "\n")
                operations.append(Operation(kind: .file, title: (path as NSString).lastPathComponent, detail: path,
                                            body: limited(body)))
            }
            index += 1
        }
    }
    return operations
}

func wrapperOperations(_ source: String) -> [Operation] {
    var operations: [Operation] = []
    // Consume the whole literal before seeking the next call so code examples within it aren't treated as tools.
    var remaining = source[...]
    while !remaining.isEmpty {
        let value = String(remaining)
        guard let hit = matches(toolPattern, value).first, let range = Range(hit.range, in: value) else { break }
        let name = capture(hit, 1, value)
        let tail = value[range.upperBound...]
        let field = name == "apply_patch" ? "patch" : "cmd"
        if name != "write_stdin", let input = argumentLiteral(tail, field: field) {
            if name == "apply_patch" { operations += patches(input) }
            else { operations.append(commandOperation(input)); operations += shellFiles(input) }
            // Skip the exact argument literal's decoded source, including escapes, when it appears as the first field.
            let trimmed = tail.drop(while: { $0.isWhitespace })
            if let literal = quotedLiteral(trimmed) {
                remaining = literal.remaining
            } else if let colon = trimmed.firstIndex(of: ":"), let literal = quotedLiteral(trimmed[trimmed.index(after: colon)...]) {
                remaining = literal.remaining
            } else { remaining = tail }
        } else { remaining = tail }
    }
    return operations
}

func unwrapCommand(_ value: String) -> String {
    // Desktop events may represent argv as a quoted list: ['/bin/zsh', '-lc', 'command'].
    guard value.first == "[" else { return value }
    var rest = value.dropFirst()
    var args: [String] = []
    while let literal = quotedLiteral(rest) {
        args.append(literal.value)
        rest = literal.remaining.drop(while: { $0.isWhitespace })
        guard rest.first == "," else { break }
        rest = rest.dropFirst()
    }
    if args.count >= 3, args[1].hasSuffix("c") { return args[2] }
    return args.isEmpty ? value : args.joined(separator: " ")
}

func asDictionary(_ value: Any?) -> [String: Any] { value as? [String: Any] ?? [:] }
func string(_ value: Any?) -> String { value as? String ?? "" }
func stringID(_ value: Any?) -> String? {
    if let value = value as? String, !value.isEmpty { return value }
    if let value = value as? NSNumber { return value.stringValue }
    return nil
}
