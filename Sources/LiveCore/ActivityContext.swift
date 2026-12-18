import Foundation

/// Identity read from the Codex session metadata. Unknown identities use the session identifier.
public struct ActivityContext: Equatable, Sendable {
    public var threadID: String
    public var project: String
    public var workingDirectory: String
    public var agent: String
    public var parentThreadID: String?
    public var conversationTitle: String?

    public init(threadID: String, project: String = "", workingDirectory: String = "", agent: String = "Codex", parentThreadID: String? = nil, conversationTitle: String? = nil) {
        self.threadID = threadID
        self.project = project
        self.workingDirectory = workingDirectory
        self.agent = agent
        self.parentThreadID = parentThreadID
        self.conversationTitle = conversationTitle
    }

    public static func fallback(session: String) -> ActivityContext {
        let filename = (session as NSString).lastPathComponent
        let name = (filename as NSString).deletingPathExtension
        let suffix = String(name.suffix(36))
        return ActivityContext(threadID: UUID(uuidString: suffix) != nil ? suffix.lowercased() : (name.isEmpty ? session : name))
    }

    public var windowName: String { conversationTitle ?? "\(agent) · \(shortID)" }

    public var compactWindowName: String {
        let name = windowName
        return name.count > 5 ? String(name.prefix(5)) + "...." : name
    }

    public func withConversationNames(_ names: [String: String], preserveMissing: Bool = false) -> ActivityContext {
        var copy = self
        let resolved = names[threadID] ?? parentThreadID.flatMap { names[$0] }
        copy.conversationTitle = resolved ?? (preserveMissing ? conversationTitle : nil)
        return copy
    }

    public var shortID: String { String(threadID.suffix(5)).uppercased() }
    public var label: String {
        if project.isEmpty { return "\(agent) · \(shortID)" }
        return "\(project) · \(agent) \(shortID)"
    }
    public var colorKey: String { (project.isEmpty ? workingDirectory : project) + "|" + threadID }
    public var projectKey: String { workingDirectory.isEmpty ? project : workingDirectory }

    public func withWorkingDirectory(_ path: String) -> ActivityContext {
        guard !path.isEmpty else { return self }
        var copy = self
        let expanded = (path as NSString).expandingTildeInPath
        let resolved: URL
        if expanded.hasPrefix("/") || workingDirectory.isEmpty {
            resolved = URL(fileURLWithPath: expanded)
        } else {
            resolved = URL(fileURLWithPath: workingDirectory).appendingPathComponent(expanded)
        }
        copy.workingDirectory = resolved.standardizedFileURL.path
        copy.project = resolved.standardizedFileURL.lastPathComponent
        return copy
    }

    /// A literal leading cd is part of the observed shell input, and identifies its actual intended workspace.
    public func forCommand(_ command: String) -> ActivityContext {
        let pattern = #"^\s*(?:cd\s+(?:--\s+)?|git\s+-C\s+)(?:'([^']+)'|"([^"]+)"|([^\s;&|]+))(?=\s|;|&|$)"#
        guard let regex = try? NSRegularExpression(pattern: pattern), let match = matches(regex, command).first else { return self }
        let path = [capture(match, 1, command), capture(match, 2, command), capture(match, 3, command)].first { !$0.isEmpty } ?? ""
        guard !path.isEmpty, !path.contains("$"), !path.contains("`") else { return self }
        return withWorkingDirectory(path)
    }

    public func forFile(_ path: String) -> ActivityContext {
        guard !path.isEmpty else { return self }
        let file = path.hasPrefix("/") ? URL(fileURLWithPath: path) : URL(fileURLWithPath: workingDirectory.isEmpty ? "/" : workingDirectory).appendingPathComponent(path)
        var folder = file.deletingLastPathComponent().standardizedFileURL
        for _ in 0..<8 {
            if FileManager.default.fileExists(atPath: folder.appendingPathComponent(".git").path) {
                return withWorkingDirectory(folder.path)
            }
            let parent = folder.deletingLastPathComponent()
            if parent == folder { break }
            folder = parent
        }
        return self
    }
}

public struct ActivityHistory {
    public private(set) var entries: [ActivityCompletion] = []
    public let limit: Int
    public init(limit: Int = 40) { self.limit = max(1, limit) }

    public mutating func refreshConversationNames(_ names: [String: String]) {
        entries = entries.map { completion in
            var activity = completion.activity
            activity.context = activity.context.withConversationNames(names, preserveMissing: true)
            return ActivityCompletion(activity: activity, outcome: completion.outcome, finishedAt: completion.finishedAt)
        }
    }

    public mutating func record(_ new: [ActivityCompletion]) {
        guard !new.isEmpty else { return }
        var byID = Dictionary(uniqueKeysWithValues: entries.map { ($0.activity.id, $0) })
        for completion in new { byID[completion.activity.id] = completion }
        entries = Array(byID.values.sorted { a, b in
            a.finishedAt == b.finishedAt ? a.activity.id < b.activity.id : a.finishedAt > b.finishedAt
        }.prefix(limit))
    }
}
