import AppKit
import LiveCore

/// Lightweight token coloring. Source characters, indentation and line endings are preserved.
enum CodeSyntax {
    private static let keywords = Set("""
        abstract actor any as assert async await break case catch class const continue def default defer delete do else enum export extends final finally fn for from func function get guard if impl import in init interface internal is lambda let match mod mut namespace new nonlocal not open operator override package pass private protected protocol public raise readonly repeat require return self Self set static struct super switch throw throws trait try type typealias typeof union unsafe use using var void when where while with yield select SELECT insert INSERT update UPDATE delete DELETE from FROM where WHERE join JOIN group GROUP order ORDER values VALUES create CREATE table TABLE null NULL and AND or OR
        """.split(whereSeparator: \.isWhitespace).map(String.init))
    private static let literals = Set(["true", "false", "nil", "null", "undefined", "None", "True", "False", "NaN", "Infinity"])
    private static let typeNames = Set(["bool", "int", "float", "double", "string", "number", "boolean", "char", "str", "list", "dict", "tuple", "set", "usize", "u8", "i32", "i64", "void"])
    private static let declaration = Set(["func", "function", "def", "fn", "class", "struct", "enum", "interface", "protocol", "type", "typealias", "trait"])
    private static let tokenPattern = #"(?<block>/\*[\s\S]*?\*/|<!--[\s\S]*?-->)|(?<slash>//[^\r\n]*)|(?<hash>[#][^\r\n]*)|(?<string>\"\"\"[\s\S]*?\"\"\"|'''[\s\S]*?'''|\"(?:\\.|[^\"\\\r\n])*\"|'(?:\\.|[^'\\\r\n])*'|`(?:\\.|[^`\\])*`)|(?<number>\b(?:0[xX][0-9a-fA-F_]+|0[bB][01_]+|\d[\d_]*(?:\.\d[\d_]*)?(?:[eE][+-]?\d+)?)\b)|(?<identifier>[$@]?[\p{L}_][\p{L}\p{N}_$]*)|(?<operator>[+*/%=&|!<>~^?:-]+)|(?<punct>[(){}\[\],.;])"#
    private static let lexer = try! NSRegularExpression(pattern: tokenPattern)
    private static let hashLanguages: Set<String> = ["py", "rb", "sh", "bash", "zsh", "fish", "yaml", "yml", "toml", "ini", "conf", "dockerfile", "makefile", "r", "pl"]
    private static let markupLanguages: Set<String> = ["html", "htm", "xml", "svg", "vue", "svelte"]

    static let font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)

    static func baseAttributes(color: NSColor = Theme.ink) -> [NSAttributedString.Key: Any] {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 3.5
        paragraph.defaultTabInterval = (" " as NSString).size(withAttributes: [.font: font]).width * 4
        paragraph.tabStops = []
        return [.font: font, .foregroundColor: color, .paragraphStyle: paragraph]
    }

    static func render(_ activity: Activity, terminal: TerminalAppearance? = nil) -> NSAttributedString {
        if activity.kind == .terminal {
            let style = terminal ?? TerminalAppearance(command: activity.body)
            let result = NSMutableAttributedString(string: "❯  ", attributes: baseAttributes(color: style.accent))
            let command = activity.body.count > 16_000 ? String(activity.body.prefix(16_000)) + "\n…" : activity.body
            result.append(highlight(command + "\n", path: "shell.sh", diff: false))
            if !activity.output.isEmpty {
                var section = baseAttributes(color: TerminalAppearance.quiet)
                section[.font] = NSFont.monospacedSystemFont(ofSize: 10, weight: .semibold)
                result.append(NSAttributedString(string: "\nOUTPUT\n", attributes: section))
                result.append(NSAttributedString(string: String(activity.output.suffix(16_000)), attributes: baseAttributes(color: TerminalAppearance.output)))
            }
            return result
        }
        let source = activity.body.count > 32_000 ? String(activity.body.prefix(32_000)) + "\n…" : activity.body
        return highlight(source, path: activity.detail, diff: activity.isDiff)
    }

    static func highlight(_ source: String, path: String, diff: Bool) -> NSAttributedString {
        let result = NSMutableAttributedString(string: source, attributes: baseAttributes())
        let ns = source as NSString
        let ext = (path as NSString).pathExtension.lowercased()
        let language = ext.isEmpty ? (path as NSString).lastPathComponent.lowercased() : ext
        let hashComments = hashLanguages.contains(language)
        let markup = markupLanguages.contains(language)
        var previousIdentifier = ""
        let whole = NSRange(location: 0, length: ns.length)
        for token in lexer.matches(in: source, range: whole) {
            let range = token.range
            let value = ns.substring(with: range)
            let color: NSColor
            if token.range(withName: "block").location != NSNotFound || token.range(withName: "slash").location != NSNotFound {
                color = Theme.comment
            } else if token.range(withName: "hash").location != NSNotFound {
                if !hashComments { continue }
                color = Theme.comment
            } else if token.range(withName: "string").location != NSNotFound {
                let isKey = followingNonspace(in: ns, after: NSMaxRange(range)) == 58 && ["json", "jsonc", "yaml", "yml"].contains(language)
                color = isKey ? Theme.property : Theme.string
            } else if token.range(withName: "number").location != NSNotFound {
                color = Theme.number
            } else if token.range(withName: "identifier").location != NSNotFound {
                if literals.contains(value) { color = Theme.number }
                else if keywords.contains(value) { color = Theme.keyword }
                else if typeNames.contains(value) || value.first?.isUppercase == true { color = Theme.type }
                else if declaration.contains(previousIdentifier) || followingNonspace(in: ns, after: NSMaxRange(range)) == 40 { color = Theme.function }
                else if precedingNonspace(in: ns, before: range.location) == 46 || (markup && followingNonspace(in: ns, after: NSMaxRange(range)) == 61) { color = Theme.property }
                else if value.hasPrefix("$") || value.hasPrefix("@") { color = Theme.property }
                else { color = Theme.ink }
                previousIdentifier = value
            } else {
                color = Theme.punctuation
            }
            result.addAttribute(.foregroundColor, value: color, range: range)
        }
        if diff {
            ns.enumerateSubstrings(in: whole, options: [.byLines, .substringNotRequired]) { _, line, _, _ in
                guard line.length > 0 else { return }
                let marker = ns.character(at: line.location)
                if marker == 43 || marker == 45 {
                    let color = marker == 43 ? Theme.file : Theme.deletion
                    result.addAttribute(.backgroundColor, value: color.withAlphaComponent(0.085), range: line)
                    result.addAttribute(.foregroundColor, value: color, range: NSRange(location: line.location, length: 1))
                } else if marker == 64 {
                    result.addAttribute(.foregroundColor, value: Theme.terminal, range: line)
                }
            }
        }
        return result
    }

    private static func followingNonspace(in text: NSString, after offset: Int) -> unichar? {
        var index = offset
        while index < text.length {
            let character = text.character(at: index)
            if character != 32 && character != 9 { return character }
            index += 1
        }
        return nil
    }

    private static func precedingNonspace(in text: NSString, before offset: Int) -> unichar? {
        var index = offset - 1
        while index >= 0 {
            let character = text.character(at: index)
            if character != 32 && character != 9 { return character }
            index -= 1
        }
        return nil
    }
}
