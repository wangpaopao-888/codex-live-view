using System;
using System.Collections.Generic;
using System.Linq;
using System.Text.RegularExpressions;

namespace CodexLiveView
{
    /// <summary>Presentation-only filtering. The source logs and commands are never rewritten.</summary>
    internal sealed class SecretRedactor
    {
        private const string Mask = "********";
        private const string Field = @"(?:[A-Za-z0-9_.-]{0,64}(?:passwords?|passwd|passphrase|pwd|secrets?|tokens?|salt|(?:api|access|private|public|secret|client|app|auth|signing|encryption|ssh|session)[_-]?keys?|credentials?|authorization|cookie)(?:[_-]?(?:id|hash|value|confirm|confirmation))?|(?:[A-Za-z0-9_.-]{0,64}[_-])?pass|sshpass|rediscli_auth|pin(?:[_-]?code)?|otp|verification[_-]?code|key|密码|口令|密钥|私钥|令牌|验证码)";
        private static readonly Regex[] Prefixes = new[] {
            Rx(@"(?<![A-Za-z0-9_])(?:\\?[""'])?" + Field + @"(?:\\?[""'])?(?:[ \t]*\])?[ \t]*(?::[ \t]*[A-Za-z][A-Za-z0-9_?.<>\[\]]*[ \t]*)?(?:===|!==|==|!=|:=|=|:|：)[ \t]*"),
            Rx(@"(?<![\w-])--(?:[A-Za-z0-9_-]{0,40}(?:password|passwd|passphrase|token|secret|(?:api|access|private|client|auth)[_-]?key)|pass|key|identity-file)(?:[""'][ \t]*,[ \t]*|[ \t]*=[ \t]*|[ \t]+)"),
            Rx(@"\bbearer[ \t]+"), Rx(@"\b(?:identified[ \t]+by|password)[ \t]+(?=[""'])"),
            Rx(@"\b(?:sshpass|mysql|mysqldump|mariadb|docker[ \t]+login|podman[ \t]+login)\b[^\r\n;|]*?[ \t]+(?-i:-p)[ \t]*"),
            Rx(@"\bredis-cli\b[^\r\n;|]*?[ \t]+-a[ \t]*"),
            Rx(@"\b(?:ssh|scp|sftp|rsync|ssh-keygen)\b[^\r\n;|]*?[ \t]+(?-i:-i)[ \t]*"),
            Rx(@"\bIdentityFile[ \t]*(?:=[ \t]*|[ \t]+)")
        };
        private static readonly Tuple<Regex,int>[] Direct = new[] {
            Rule(@"-----BEGIN (?:[A-Z0-9 -]+ )?PRIVATE KEY(?: BLOCK)?-----([\s\S]*?)(?=-----END (?:[A-Z0-9 -]+ )?PRIVATE KEY(?: BLOCK)?-----|\z)", 1),
            Rule(@"\b[a-z][a-z0-9+.-]*://[^/\s:@""']+:([^@\s/""']+)@", 1),
            Rule(@"\b(?:curl|wget)\b[^\r\n;|]*?[ \t]+(?:-u|--user)(?:[ \t]+|=)[""']?[^\s:""']+:([^\s""']+)", 1),
            Rule(@"\b(?:Authorization|Proxy-Authorization|Set-Cookie|Cookie)[ \t]*:[ \t]*([^\r\n""']+)", 1),
            Rule(@"\b(?:gh[pousr]_[A-Za-z0-9_]+|github_pat_[A-Za-z0-9_]+|sk-[A-Za-z0-9_-]+|[sr]k_(?:live|test)_[A-Za-z0-9]+|xox[baprs]-[A-Za-z0-9-]+|(?:AKIA|ASIA|LTAI|AIza)[A-Za-z0-9_-]+)", 0),
            Rule(@"\beyJ[A-Za-z0-9_-]+(?:\.[A-Za-z0-9_-]*){1,2}", 0),
            Rule(@"\b(?:ssh-rsa|ssh-ed25519|ecdsa-sha2-nistp[0-9]+)[ \t]+([A-Za-z0-9+/=]+)", 1),
            Rule(@"(?m)^[ \t+\-]*" + Field + @"[ \t]*:[ \t]*[|>][-+]?[ \t]*\r?\n((?:[ \t]+[^\r\n]*(?:\r?\n|\z))+)", 1)
        };
        private static Regex Rx(string pattern) => new Regex(pattern, RegexOptions.IgnoreCase | RegexOptions.CultureInvariant | RegexOptions.Compiled, TimeSpan.FromMilliseconds(250));
        private static Tuple<Regex,int> Rule(string pattern, int group) => Tuple.Create(Rx(pattern), group);
        private readonly List<string> known = new List<string>();

        private static List<Tuple<int,int>> Ranges(string text)
        {
            var result = new List<Tuple<int,int>>();
            foreach (var re in Prefixes)
                foreach (Match match in re.Matches(text))
                {
                    int start = match.Index + match.Length, end = start;
                    if (start >= text.Length) continue;
                    char quote = '\0'; bool escaped = false, triple = false;
                    if (text[start] == '"' || text[start] == '\'' || text[start] == '`')
                    { quote = text[start++]; if (start + 1 < text.Length && text[start] == quote && text[start + 1] == quote) { start += 2; triple = true; } }
                    else if (start + 1 < text.Length && text[start] == '\\' && (text[start + 1] == '"' || text[start + 1] == '\'')) { quote = text[start + 1]; start += 2; escaped = true; }
                    if (start < text.Length && quote == '\0' && (text[start] == '[' || text[start] == '{'))
                    {
                        var closing = text[start++] == '[' ? ']' : '}'; end = start;
                        int depth = 1; char nested = '\0';
                        while (end < text.Length)
                        {
                            char ch = text[end];
                            if (nested != '\0') { if (ch == '\\' && end + 1 < text.Length) { end += 2; continue; } if (ch == nested) nested = '\0'; }
                            else if (ch == '"' || ch == '\'') nested = ch;
                            else if (ch == '[' || ch == '{') depth++;
                            else if ((ch == ']' || ch == '}') && --depth == 0 && ch == closing) break;
                            end++;
                        }
                    }
                    else
                    {
                        end = start; bool allowSpaces = match.Value.TrimEnd().EndsWith(":") || match.Value.TrimEnd().EndsWith("：");
                        while (end < text.Length)
                        {
                            char ch = text[end];
                            if (quote != '\0')
                            {
                                if (ch == '\\' && end + 1 < text.Length) { if (escaped && text[end + 1] == quote) break; end += 2; continue; }
                                if (!escaped && ch == quote && (!triple || end + 2 < text.Length && text[end + 1] == quote && text[end + 2] == quote)) break;
                            }
                            else if (ch == '\r' || ch == '\n' || (!allowSpaces && char.IsWhiteSpace(ch)) || "\"'`,;()[]{}&|".Contains(ch)) break;
                            end++;
                        }
                    }
                    if (end > start) result.Add(Tuple.Create(start, end));
                }
            foreach (var rule in Direct)
                foreach (Match match in rule.Item1.Matches(text))
                { var group = match.Groups[rule.Item2]; if (group.Success && group.Length > 0) result.Add(Tuple.Create(group.Index, group.Index + group.Length)); }
            return result;
        }

        public void Learn(string text)
        {
            if (string.IsNullOrEmpty(text)) return;
            try
            {
                foreach (var range in Ranges(text))
                {
                    string value = text.Substring(range.Item1, range.Item2 - range.Item1);
                    if (value.Length < 4 || value.Length > 512 || value.Contains(Mask) || value.Contains("\n") || value.StartsWith("$") || known.Contains(value)) continue;
                    if (new[] { "password", "secret", "token", "bearer", "basic", "string", "true", "false", "null", "undefined" }.Contains(value.ToLowerInvariant())) continue;
                    known.Add(value);
                }
            }
            catch (RegexMatchTimeoutException) { /* Mask() fails closed for the affected text. */ }
            if (known.Count > 128) known.RemoveRange(0, known.Count - 128);
        }

        public string MaskText(string text)
        {
            if (string.IsNullOrEmpty(text)) return text ?? "";
            try
            {
                var ranges = Ranges(text);
                foreach (var value in known)
                {
                    int at = 0;
                    while ((at = text.IndexOf(value, at, StringComparison.Ordinal)) >= 0) { ranges.Add(Tuple.Create(at, at + value.Length)); at += value.Length; }
                }
                var merged = new List<Tuple<int,int>>();
                foreach (var range in ranges.OrderBy(r => r.Item1))
                    if (merged.Count > 0 && range.Item1 <= merged.Last().Item2) { var last = merged.Last(); merged[merged.Count - 1] = Tuple.Create(last.Item1, Math.Max(last.Item2, range.Item2)); }
                    else merged.Add(range);
                foreach (var range in merged.AsEnumerable().Reverse())
                {
                    string value = text.Substring(range.Item1, range.Item2 - range.Item1);
                    text = text.Substring(0, range.Item1) + Regex.Replace(value, @"[^\r\n]+", Mask) + text.Substring(range.Item2);
                }
                return text;
            }
            catch (RegexMatchTimeoutException) { return "******** [display text withheld]"; }
        }

        public Batch Redact(Batch raw)
        {
            foreach (var task in raw.Active.Concat(raw.Completed).Concat(raw.History))
                foreach (var text in new[] { task.Body, task.Output, task.Path, task.Name }) Learn(text);
            Activity Safe(Activity task)
            {
                var copy = task.Copy(); copy.Name = MaskText(copy.Name); copy.Body = MaskText(copy.Body); copy.Output = MaskText(copy.Output); copy.Path = MaskText(copy.Path);
                copy.Title = copy.IsFile ? MaskText(copy.Title) : new string(copy.Body.Split('\n')[0].Take(100).ToArray()); return copy;
            }
            return new Batch { Active = raw.Active.Select(Safe).ToList(), Completed = raw.Completed.Select(Safe).ToList(), History = raw.History.Select(Safe).ToList(), EndedRoots = new HashSet<string>(raw.EndedRoots) };
        }
    }
}
