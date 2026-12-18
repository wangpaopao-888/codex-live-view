import Foundation

/// Masks sensitive literals before any activity reaches the presentation layer.
/// Recognized values are remembered only in this process so an echoed value is masked too.
public struct DisplayRedactor {
    private static let mask = "********"
    private static let field = #"(?:[A-Za-z0-9_.-]{0,64}(?:passwords?|passwd|passphrase|pwd|secrets?|tokens?|salt|(?:api|access|private|public|secret|client|app|auth|signing|encryption|ssh|session)[_-]?keys?|credentials?|authorization|cookie)(?:[_-]?(?:id|hash|value|confirm|confirmation))?|(?:[A-Za-z0-9_.-]{0,64}[_-])?pass|sshpass|rediscli_auth|pin(?:[_-]?code)?|otp|(?:mfa|verification)[_-]?code|key|密码|口令|密钥|秘钥|私钥|令牌|验证码)"#
    private static let assignment = #"(?i)(?<![A-Za-z0-9_])(?:\\?["'])?"# + field + #"(?:\\?["'])?(?:[ \t]*\])?[ \t]*(?::[ \t]*[A-Za-z][A-Za-z0-9_?.<>\[\]]*[ \t]*)?(?:===|!==|==|!=|:=|=|:|：)[ \t]*"#

    // These expressions end immediately before the value, including an optional opening quote.
    private static let valuePrefixes: [NSRegularExpression] = [
        assignment,
        #"(?i)(?<![\w-])--(?:[A-Za-z0-9_-]{0,40}(?:password|passwd|passphrase|token|secret|(?:api|access|private|client|auth)[_-]?key)|password|passwd|passphrase|pass|token|secret|key|identity-file)(?:["'][ \t]*,[ \t]*|[ \t]*=[ \t]*|[ \t]+)"#,
        #"(?i)\bbearer[ \t]+"#,
        #"(?i)\b(?:password|passphrase|api[ _-]?key|secret[ _-]?key|token)[ \t]+is[ \t]+"#,
        #"(?i)\b(?:identified[ \t]+by|password)[ \t]+(?=["'])"#,
        #"(?i)\bpass:(?=[^\s])"#,
        #"(?i)\b(?:sshpass|mysql|mysqldump|mariadb|docker[ \t]+login|podman[ \t]+login)\b[^\r\n;|]*?[ \t]+(?-i:-p)(?:[ \t]+)?"#,
        #"(?i)\bredis-cli\b[^\r\n;|]*?[ \t]+-a[ \t]*"#,
        #"(?i)\b(?:ssh|scp|sftp|rsync|ssh-keygen)\b[^\r\n;|]*?[ \t]+(?-i:-i)[ \t]*"#,
        #"(?i)(?<![\w.-])IdentityFile[ \t]*(?:=[ \t]*|[ \t]+)"#
    ].map { try! NSRegularExpression(pattern: $0) }

    // Direct captures cover serialized credentials and well-known key formats without a field name.
    private static let captureRules: [(regex: NSRegularExpression, group: Int)] = [
        (#"(?is)-----BEGIN (?:[A-Z0-9 -]+ )?PRIVATE KEY(?: BLOCK)?-----([\s\S]*?)(?=-----END (?:[A-Z0-9 -]+ )?PRIVATE KEY(?: BLOCK)?-----|\z)"#, 1),
        (#"(?i)\b[a-z][a-z0-9+.-]*://[^/\s:@"']+:([^@\s/"']+)@"#, 1),
        (#"(?i)\b(?:curl|wget)\b[^\r\n;|]*?[ \t]+(?:-u|--user)(?:[ \t]+|=)["']?[^\s:"']+:([^\s"']+)"#, 1),
        (#"(?i)\b(?:Authorization|Proxy-Authorization)[ \t]*:[ \t]*(?:Bearer|Basic)[ \t]+([^\s"',;]+)"#, 1),
        (#"(?i)\b(?:Authorization|Proxy-Authorization|Set-Cookie|Cookie)[ \t]*:[ \t]*([^\r\n"']+)"#, 1),
        (#"(?i)\b(?:gh[pousr]_[A-Za-z0-9_]+|github_pat_[A-Za-z0-9_]+|sk-[A-Za-z0-9_-]+|[sr]k_(?:live|test)_[A-Za-z0-9]+|xox[baprs]-[A-Za-z0-9-]+|(?:AKIA|ASIA|LTAI|AIza)[A-Za-z0-9_-]+)"#, 0),
        (#"\beyJ[A-Za-z0-9_-]+(?:\.[A-Za-z0-9_-]*){1,2}"#, 0),
        (#"(?i)\b(?:ssh-rsa|ssh-ed25519|ecdsa-sha2-nistp[0-9]+)[ \t]+([A-Za-z0-9+/=]+)"#, 1),
        (#"(?im)^[ \t+\-]*"# + field + #"[ \t]*:[ \t]*[|>][-+]?[ \t]*\r?\n((?:[ \t]+[^\r\n]*(?:\r?\n|\z))+)"#, 1)
    ].map { (try! NSRegularExpression(pattern: $0.0), $0.1) }

    private static let nonNewline = try! NSRegularExpression(pattern: #"[^\r\n]+"#)
    private var knownValues: [String] = []
    private var knownPattern: NSRegularExpression?

    public init() {}

    public mutating func redact(_ batch: ActivityBatch) -> ActivityBatch {
        let activities = batch.active + batch.completed.map(\.activity) + batch.recentHistory.map(\.activity)
        var learned = false
        for activity in activities {
            let context = activity.context
            for text in [activity.body, activity.output, activity.detail, context.workingDirectory,
                         context.project, context.agent, context.conversationTitle ?? ""] {
                learned = learn(in: text) || learned
            }
        }
        for name in batch.conversationNames?.values ?? Dictionary<String, String>().values {
            learned = learn(in: name) || learned
        }
        if learned {
            let alternatives = knownValues.sorted { $0.count > $1.count }.map(NSRegularExpression.escapedPattern(for:))
            knownPattern = try? NSRegularExpression(pattern: alternatives.joined(separator: "|"))
        }

        return ActivityBatch(active: batch.active.map(redactActivity),
                             completed: batch.completed.map(redactCompletion),
                             recentHistory: batch.recentHistory.map(redactCompletion),
                             conversationNames: batch.conversationNames?.mapValues(maskText),
                             turns: batch.turns, endedTurns: batch.endedTurns)
    }

    private mutating func learn(in source: String) -> Bool {
        guard !source.isEmpty else { return false }
        let original = source as NSString
        var changed = false
        for range in Self.detectedRanges(in: source) {
            let value = original.substring(with: range)
            guard (4...512).contains(value.count), !value.contains(where: \.isNewline),
                  !value.hasPrefix("$"), !value.hasPrefix("<"), !value.contains("********"),
                  !["password", "passphrase", "secret", "token", "string", "credential", "authorization", "bearer", "basic", "undefined", "true", "false", "null", "none", "value", "test"].contains(value.lowercased()),
                  !knownValues.contains(value) else { continue }
            knownValues.append(value)
            changed = true
        }
        if knownValues.count > 128 { knownValues.removeFirst(knownValues.count - 128) }
        return changed
    }

    private func redactActivity(_ activity: Activity) -> Activity {
        var result = activity
        result.body = maskText(activity.body)
        result.output = maskText(activity.output)
        result.detail = maskText(activity.detail)
        result.title = activity.kind == .terminal && !result.body.isEmpty
            ? commandOperation(result.body).title : maskText(activity.title)
        result.context.conversationTitle = activity.context.conversationTitle.map(maskText)
        result.context.project = maskText(activity.context.project)
        result.context.workingDirectory = maskText(activity.context.workingDirectory)
        result.context.agent = maskText(activity.context.agent)
        return result
    }

    private func redactCompletion(_ completion: ActivityCompletion) -> ActivityCompletion {
        ActivityCompletion(activity: redactActivity(completion.activity), outcome: completion.outcome, finishedAt: completion.finishedAt)
    }

    private func maskText(_ source: String) -> String {
        guard !source.isEmpty else { return source }
        var ranges = Self.detectedRanges(in: source)
        if let knownPattern {
            ranges += knownPattern.matches(in: source, range: NSRange(source.startIndex..., in: source)).map(\.range)
        }
        guard !ranges.isEmpty else { return source }
        let sorted = ranges.sorted { $0.location < $1.location }
        var combined: [NSRange] = []
        for range in sorted where range.length > 0 {
            if let last = combined.last, range.location <= NSMaxRange(last) {
                combined[combined.count - 1] = NSUnionRange(last, range)
            } else { combined.append(range) }
        }
        let result = NSMutableString(string: source)
        for range in combined.reversed() {
            let value = result.substring(with: range)
            let replacement = Self.nonNewline.stringByReplacingMatches(in: value, range: NSRange(value.startIndex..., in: value), withTemplate: Self.mask)
            result.replaceCharacters(in: range, with: replacement)
        }
        return result as String
    }

    private static func detectedRanges(in source: String) -> [NSRange] {
        guard !source.isEmpty else { return [] }
        let full = NSRange(source.startIndex..., in: source)
        let text = source as NSString
        var ranges: [NSRange] = []
        for regex in valuePrefixes {
            for match in regex.matches(in: source, range: full) {
                let prefix = text.substring(with: match.range).trimmingCharacters(in: .whitespaces)
                let allowSpaces = prefix.hasSuffix(":") || prefix.hasSuffix("：") || prefix.lowercased().hasSuffix(" is")
                if let value = valueRange(in: text, at: NSMaxRange(match.range), allowSpaces: allowSpaces) { ranges.append(value) }
            }
        }
        for rule in captureRules {
            for match in rule.regex.matches(in: source, range: full) {
                let range = match.range(at: rule.group)
                if range.location != NSNotFound && range.length > 0 { ranges.append(range) }
            }
        }
        return ranges
    }

    /// Accept quoted, escaped-quoted and unquoted literals, including a partial value at the end of live output.
    private static func valueRange(in text: NSString, at offset: Int, allowSpaces: Bool) -> NSRange? {
        guard offset < text.length else { return nil }
        var start = offset
        let first = text.character(at: start)
        var escapedQuote = false
        var tripleQuote = false
        var quote: unichar?
        if first == 91 || first == 123 { return collectionRange(in: text, at: start) }
        if [34, 39, 96].contains(first) {
            quote = first
            start += 1
            if start + 1 < text.length && text.character(at: start) == first && text.character(at: start + 1) == first {
                tripleQuote = true
                start += 2
            }
        } else if first == 92, start + 1 < text.length, [34, 39].contains(text.character(at: start + 1)) {
            escapedQuote = true
            quote = text.character(at: start + 1)
            start += 2
        }

        var end = start
        while end < text.length {
            let character = text.character(at: end)
            if let quote {
                if character == 92, end + 1 < text.length {
                    if escapedQuote {
                        var afterSlashes = end + 1
                        while afterSlashes < text.length && text.character(at: afterSlashes) == 92 { afterSlashes += 1 }
                        if afterSlashes < text.length && text.character(at: afterSlashes) == quote {
                            if afterSlashes == end + 1 { break }
                            end = afterSlashes + 1
                            continue
                        }
                    }
                    end += 2
                    continue
                }
                if !escapedQuote && character == quote {
                    if !tripleQuote || (end + 2 < text.length && text.character(at: end + 1) == quote && text.character(at: end + 2) == quote) { break }
                }
            } else if character == 10 || character == 13 || (!allowSpaces && (character == 9 || character == 32)) || [34, 39, 96, 44, 59, 40, 41, 91, 93, 123, 125, 38, 124].contains(character) {
                break
            } else if character == 92, end + 1 < text.length {
                end += 2
                continue
            }
            end += 1
        }
        guard end > start else { return nil }
        return NSRange(location: start, length: end - start)
    }

    private static func collectionRange(in text: NSString, at offset: Int) -> NSRange? {
        var stack: [unichar] = [text.character(at: offset) == 91 ? 93 : 125]
        var quote: unichar?
        var end = offset + 1
        while end < text.length {
            let character = text.character(at: end)
            if let activeQuote = quote {
                if character == 92 && end + 1 < text.length { end += 2; continue }
                if character == activeQuote { quote = nil }
            } else if character == 34 || character == 39 || character == 96 {
                quote = character
            } else if character == 91 || character == 123 {
                stack.append(character == 91 ? 93 : 125)
            } else if character == stack.last {
                stack.removeLast()
                if stack.isEmpty { break }
            }
            end += 1
        }
        return end > offset + 1 ? NSRange(location: offset + 1, length: end - offset - 1) : nil
    }
}
