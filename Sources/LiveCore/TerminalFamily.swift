import Foundation

/// A visual category inferred from the executable and its arguments. The full original
/// command remains visible; this only selects the terminal panel's appearance.
public enum TerminalFamily: String, Sendable {
    case shell, build, test, versionControl, network

    public static func classify(_ command: String) -> TerminalFamily {
        classification(command).family
    }

    public static func displayName(for command: String) -> String {
        let result = classification(command)
        switch result.family {
        case .shell: return "终端"
        case .build: return "编译"
        case .test: return "测试"
        case .versionControl: return "Git"
        case .network:
            if ["ssh", "scp", "sftp"].contains(result.executable) { return result.executable.uppercased() }
            if ["curl", "wget"].contains(result.executable) { return "HTTP" }
            return "网络"
        }
    }

    private static func classification(_ command: String) -> (family: TerminalFamily, executable: String) {
        let firstLine = command.split(separator: "\n", maxSplits: 1).first.map(String.init) ?? command
        for segment in shellSegments(firstLine) {
            var words = segment.split(whereSeparator: \.isWhitespace).map(String.init)
            while let word = words.first, ["sudo", "env", "command", "time", "noglob"].contains(word) || word.contains("=") {
                words.removeFirst()
            }
            guard let first = words.first else { continue }
            let executable = (first as NSString).lastPathComponent.lowercased()
            let arguments = Set(words.dropFirst().map { $0.lowercased() })
            if ["git", "gh", "svn", "hg"].contains(executable) { return (.versionControl, executable) }
            if ["ssh", "scp", "sftp", "rsync", "curl", "wget", "ping", "nc", "smbclient"].contains(executable) { return (.network, executable) }
            if ["pytest", "jest", "vitest", "mocha", "unittest"].contains(executable) { return (.test, executable) }
            let runners = ["swift", "xcodebuild", "npm", "pnpm", "yarn", "bun", "cargo", "go", "make", "gradle", "mvn", "dotnet", "node", "python", "python3", "uv", "npx"]
            if runners.contains(executable) && !arguments.isDisjoint(with: ["test", "--test", "tests", "pytest", "unittest", "check", "check-test"]) { return (.test, executable) }
            if ["xcodebuild", "make", "cmake", "ninja", "clang", "clang++", "gcc", "g++", "swiftc", "tsc", "webpack", "esbuild", "gradle", "mvn"].contains(executable) { return (.build, executable) }
            if (runners.contains(executable) || executable == "vite") && !arguments.isDisjoint(with: ["build", "compile", "bundle", "assemble", "package"]) { return (.build, executable) }
        }
        return (.shell, "")
    }

    private static func shellSegments(_ command: String) -> [String] {
        var segments: [String] = []
        var current = ""
        var quote: Character?
        var escaped = false
        for character in command {
            if escaped {
                current.append(character)
                escaped = false
            } else if character == "\\", quote != "'" {
                current.append(character)
                escaped = true
            } else if let activeQuote = quote {
                current.append(character)
                if character == activeQuote { quote = nil }
            } else if character == "'" || character == "\"" || character == "`" {
                quote = character
                current.append(character)
            } else if character == ";" || character == "&" || character == "|" {
                if !current.isEmpty { segments.append(current); current = "" }
            } else {
                current.append(character)
            }
        }
        if !current.isEmpty { segments.append(current) }
        return segments
    }
}
