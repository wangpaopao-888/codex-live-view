using System;
using System.Collections;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;
using System.Web.Script.Serialization;

namespace CodexLiveView
{
    internal sealed class SessionMonitor : IDisposable
    {
        private sealed class Cursor { public long Offset; public List<byte> Pending = new List<byte>(); public bool SkipFirst; }
        private readonly string home, root;
        private readonly Action<Batch> publish;
        private readonly JavaScriptSerializer json = new JavaScriptSerializer { MaxJsonLength = 8 * 1024 * 1024, RecursionLimit = 100 };
        private readonly SecretRedactor redactor = new SecretRedactor();
        private readonly Dictionary<string, Cursor> cursors = new Dictionary<string, Cursor>();
        private readonly Dictionary<string, Activity> active = new Dictionary<string, Activity>();
        private readonly Dictionary<string, List<string>> groups = new Dictionary<string, List<string>>();
        private readonly Dictionary<string, string> roots = new Dictionary<string, string>();
        private readonly Dictionary<string, string> turns = new Dictionary<string, string>();
        private readonly Dictionary<string, string> threads = new Dictionary<string, string>();
        private readonly Dictionary<string, string> parents = new Dictionary<string, string>();
        private readonly Dictionary<string, string> names = new Dictionary<string, string>();
        private readonly Dictionary<string, string> workdirs = new Dictionary<string, string>();
        private readonly HashSet<string> seenCalls = new HashSet<string>(), ended = new HashSet<string>();
        private readonly HashSet<string> inferredTurns = new HashSet<string>();
        private readonly List<Activity> completed = new List<Activity>(), history = new List<Activity>();
        private readonly List<Activity> recentlyFinished = new List<Activity>();
        private readonly DateTimeOffset started = DateTimeOffset.UtcNow;
        private Timer timer;
        private int busy, ticks;
        private bool first = true, changed;
        private DateTime indexWrite;
        public bool Healthy { get; private set; }
        public SessionMonitor(string codexHome, Action<Batch> onBatch) { home = codexHome; root = Path.Combine(home, "sessions"); publish = onBatch; }
        public void Start() { timer = new Timer(_ => Tick(), null, 0, 250); }
        public void Dispose() { timer?.Dispose(); }

        private void Tick()
        {
            if (Interlocked.Exchange(ref busy, 1) != 0) return;
            try
            {
                if (ticks++ % 12 == 0) Discover();
                if (ticks % 4 == 1) RefreshNames();
                foreach (var entry in cursors.ToArray()) Read(entry.Key, entry.Value);
                if (!changed && completed.Count == 0 && ended.Count == 0) return;
                var batch = Snapshot();
                changed = false; completed.Clear(); ended.Clear(); history.Clear();
                publish(batch);
            }
            catch (IOException) { /* A concurrently written log can be retried on the next tick. */ }
            catch (UnauthorizedAccessException) { Healthy = false; }
            finally { Volatile.Write(ref busy, 0); }
        }
        internal Batch Snapshot() => redactor.Redact(new Batch { Active = active.Values.Select(a => a.Copy()).ToList(), Completed = completed.Select(a => a.Copy()).ToList(), History = history.Select(a => a.Copy()).ToList(), EndedRoots = new HashSet<string>(ended) });

        private void Discover()
        {
            Healthy = Directory.Exists(root);
            if (!Healthy) return;
            foreach (var file in Directory.EnumerateFiles(root, "*.jsonl", SearchOption.AllDirectories))
            {
                if (cursors.ContainsKey(file)) continue;
                var info = new FileInfo(file);
                if (first && DateTime.UtcNow - info.LastWriteTimeUtc > TimeSpan.FromMinutes(15)) { cursors[file] = new Cursor { Offset = info.Length }; continue; }
                var offset = first ? Math.Max(0, info.Length - 1024 * 1024) : 0;
                cursors[file] = new Cursor { Offset = offset, SkipFirst = offset > 0 };
                if (offset > 0)
                {
                    using (var reader = new StreamReader(new FileStream(file, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete), Encoding.UTF8))
                        Ingest(file, reader.ReadLine() ?? "");
                }
            }
            first = false;
            foreach (var file in cursors.Keys.Where(p => !File.Exists(p)).ToArray()) { Finish(file, DateTimeOffset.UtcNow, TaskPhase.Cancelled); cursors.Remove(file); }
        }

        private void Read(string file, Cursor cursor)
        {
            try
            {
                using (var stream = new FileStream(file, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete))
                {
                    if (stream.Length < cursor.Offset) { cursor.Offset = 0; cursor.Pending.Clear(); cursor.SkipFirst = false; }
                    if (stream.Length == cursor.Offset) return;
                    stream.Position = cursor.Offset;
                    var bytes = new byte[(int)Math.Min(1024 * 1024, stream.Length - cursor.Offset)];
                    int n = stream.Read(bytes, 0, bytes.Length); cursor.Offset += n;
                    for (int i = 0; i < n; i++)
                    {
                        if (bytes[i] == 10)
                        {
                            if (!cursor.SkipFirst && cursor.Pending.Count > 0) Ingest(file, Encoding.UTF8.GetString(cursor.Pending.ToArray()));
                            cursor.Pending.Clear(); cursor.SkipFirst = false;
                        }
                        else if (!cursor.SkipFirst)
                        {
                            cursor.Pending.Add(bytes[i]);
                            if (cursor.Pending.Count > 8 * 1024 * 1024) { cursor.Pending.Clear(); cursor.SkipFirst = true; }
                        }
                    }
                }
            }
            catch (IOException) { }
            catch (UnauthorizedAccessException) { }
        }

        private Dictionary<string, object> Parse(string text)
        {
            try { return json.DeserializeObject(text) as Dictionary<string, object> ?? new Dictionary<string, object>(); }
            catch (ArgumentException) { return new Dictionary<string, object>(); }
            catch (InvalidOperationException) { return new Dictionary<string, object>(); }
        }
        private static object Get(Dictionary<string, object> d, string key) => d.TryGetValue(key, out var value) ? value : null;
        private static string S(Dictionary<string, object> d, string key) => Get(d, key)?.ToString() ?? "";
        private static Dictionary<string, object> D(object value) => value as Dictionary<string, object> ?? new Dictionary<string, object>();
        private static IEnumerable<object> A(object value) => value is IEnumerable sequence && !(value is string) && !(value is IDictionary) ? sequence.Cast<object>() : Enumerable.Empty<object>();
        private static string First(params string[] values) => values.FirstOrDefault(s => !string.IsNullOrEmpty(s)) ?? "";
        private static string Bound(string value, int limit = 48000) => value.Length <= limit ? value : value.Substring(value.Length - limit);
        private string CommandValue(object raw)
        {
            if (raw is string text)
            {
                if (!text.StartsWith("[")) return text;
                try { var parsed = json.DeserializeObject(text); if (parsed is object[]) return CommandValue(parsed); } catch (ArgumentException) { } catch (InvalidOperationException) { }
                return text;
            }
            string[] words = A(raw).Select(word => word?.ToString() ?? "").ToArray();
            if (words.Length >= 3 && words.Take(words.Length - 1).Any(w => w.Equals("-Command", StringComparison.OrdinalIgnoreCase) || w == "-lc" || w == "-c" || w.Equals("/c", StringComparison.OrdinalIgnoreCase))) return words.Last();
            return string.Join(" ", words);
        }
        private string Name(string session)
        {
            threads.TryGetValue(session, out var thread); parents.TryGetValue(session, out var parent);
            if (thread != null && names.TryGetValue(thread, out var name)) return name;
            if (parent != null && names.TryGetValue(parent, out name)) return name;
            string key = thread ?? Path.GetFileNameWithoutExtension(session);
            return "Codex · " + key.Substring(Math.Max(0, key.Length - 5)).ToUpperInvariant();
        }

        private void RefreshNames()
        {
            string path = Path.Combine(home, "session_index.jsonl"); if (!File.Exists(path)) return;
            var stamp = File.GetLastWriteTimeUtc(path); if (stamp == indexWrite) return; indexWrite = stamp;
            using (var reader = new StreamReader(new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete)))
            {
                string line; while ((line = reader.ReadLine()) != null) { var obj = Parse(line); string id = First(S(obj, "id"), S(obj, "thread_id")); string name = First(S(obj, "thread_name"), S(obj, "title"), S(obj, "name")); if (id != "" && name != "") names[id] = name; }
            }
            foreach (var item in active.Values) item.Name = Name(item.Session);
            changed = true;
        }

        internal void Ingest(string session, string line)
        {
            if (string.IsNullOrWhiteSpace(line) || !Regex.IsMatch(line, "session_meta|turn_context|function_call|custom_tool_call|event_msg|item\\.|turn\\.")) return;
            var obj = Parse(line); var payload = D(Get(obj, "payload")); string type = S(obj, "type"), kind = S(payload, "type");
            DateTimeOffset.TryParse(S(obj, "timestamp"), out var at); if (at == default) at = DateTimeOffset.UtcNow;
            if (type == "session_meta" || type == "turn_context")
            {
                string id = S(payload, "id"); if (type == "session_meta" && id != "") threads[session] = id;
                var source = D(Get(payload, "source")); var spawn = D(Get(D(Get(source, "subagent")), "thread_spawn"));
                string parent = S(spawn, "parent_thread_id"); if (parent != "") parents[session] = parent;
                string cwd = S(payload, "cwd"); if (cwd != "") workdirs[session] = cwd;
                if (type == "turn_context") Observe(session, payload, at);
                return;
            }
            if (type == "response_item")
            {
                string call = First(S(payload, "call_id"), S(payload, "id")), group = session + ":" + call;
                if ((kind == "function_call" || kind == "custom_tool_call") && call != "" && seenCalls.Add(group))
                {
                    if (seenCalls.Count > 8192) { seenCalls.Clear(); seenCalls.Add(group); }
                    var args = Parse(S(payload, "arguments")); string input = First(S(payload, "input"), S(payload, "arguments")); string tool = S(payload, "name");
                    if (tool == "exec_command" || tool == "shell" || tool == "shell_command") AddCommand(session, group, First(S(args, "cmd"), S(args, "command")), S(args, "workdir"), at);
                    else if (tool == "apply_patch") AddPatch(session, group, First(S(payload, "input"), S(args, "patch")), at);
                    else if (tool == "exec") ParseWrapper(session, group, input, at);
                    else if (tool == "write_stdin" || tool == "wait") Link(session, group, First(S(args, "session_id"), S(args, "cell_id")));
                }
                else if (kind == "function_call_output" || kind == "custom_tool_call_output") GroupOutput(session, group, Get(payload, "output"), at);
                return;
            }
            if (type == "event_msg")
            {
                if (kind == "task_started" || kind == "turn_started") Observe(session, payload, at);
                else if (kind == "task_complete" || kind == "turn_complete" || kind == "turn_aborted" || kind == "session_end") Finish(session, at, kind == "turn_aborted" ? TaskPhase.Cancelled : TaskPhase.Completed);
                else if (kind == "item_started" || kind == "item_completed") { if (!turns.ContainsKey(session)) Observe(session, payload, at); HandleItem(session, D(Get(payload, "item")), kind == "item_completed", at); }
                else if (kind == "exec_command_begin") AddCommand(session, session + ":" + S(payload, "call_id"), CommandValue(Get(payload, "command")), S(payload, "cwd"), at);
                else if (kind == "exec_command_output_delta" || kind == "command_execution_output_delta" || kind == "exec_command_end" || kind == "patch_apply_end")
                {
                    var ids = Group(session + ":" + S(payload, "call_id"));
                    foreach (var id in ids) if (active.TryGetValue(id, out var task))
                    {
                        task.Output = Bound(task.Output + First(S(payload, "chunk"), S(payload, "delta"), S(payload, "aggregated_output"), S(payload, "output"))); changed = true;
                        if (kind.EndsWith("_end")) Complete(task, Outcome(payload), at, Exit(payload));
                    }
                }
            }
            else if (type == "item.started" || type == "item.updated" || type == "item.completed") HandleItem(session, D(Get(obj, "item")), type == "item.completed", at);
            else if (type == "turn.started") Observe(session, obj, at);
            else if (type == "turn.completed" || type == "turn.failed") Finish(session, at, type == "turn.failed" ? TaskPhase.Failed : TaskPhase.Completed);
        }

        private void Observe(string session, Dictionary<string, object> payload, DateTimeOffset at)
        {
            string id = S(payload, "turn_id"); if (id == "") { if (!turns.ContainsKey(session)) { turns[session] = session + ":" + at.UtcTicks; roots[session] = turns[session]; inferredTurns.Add(session); } return; }
            if (turns.TryGetValue(session, out var previous) && previous != id)
            {
                if (inferredTurns.Remove(session)) { foreach (var task in active.Values.Where(a => a.Session == session)) task.Root = First(S(payload, "root_turn_id"), id); }
                else Finish(session, at, TaskPhase.Cancelled);
            }
            turns[session] = id; roots[session] = First(S(payload, "root_turn_id"), id); changed = true;
        }
        private string Root(string session, DateTimeOffset at) { if (!roots.ContainsKey(session)) Observe(session, new Dictionary<string, object>(), at); return roots[session]; }
        private void Finish(string session, DateTimeOffset at, TaskPhase outcome)
        {
            if (!roots.TryGetValue(session, out var rootId)) return;
            bool isRoot = !turns.TryGetValue(session, out var turn) || rootId == turn;
            foreach (var task in active.Values.Where(a => a.Session == session || isRoot && a.Root == rootId).ToArray()) Complete(task, outcome, at, null);
            turns.Remove(session); roots.Remove(session); inferredTurns.Remove(session);
            if (isRoot || !roots.Values.Contains(rootId)) ended.Add(rootId);
            changed = true;
        }
        private IEnumerable<string> Group(string group) => groups.TryGetValue(group, out var ids) ? ids.ToArray() : new[] { group };
        private Activity Add(string session, string group, string title, string path, string body, bool isFile, bool diff, DateTimeOffset at)
        {
            if (!groups.TryGetValue(group, out var ids)) { ids = new List<string>(); groups[group] = ids; }
            string id = group + ":" + ids.Count;
            var task = new Activity { Id = id, Group = group, Session = session, Root = Root(session, at), Name = Name(session), Title = title, Path = First(path, workdirs.TryGetValue(session, out var cwd) ? cwd : ""), Body = Bound(body), IsFile = isFile, IsDiff = diff, Began = at };
            ids.Add(id); active[id] = task; changed = true; return task;
        }
        private void AddCommand(string session, string group, string command, string cwd, DateTimeOffset at)
        {
            if (string.IsNullOrWhiteSpace(command)) return;
            Add(session, group, command.Split('\n')[0], cwd, command, false, false, at);
            foreach (Match m in Regex.Matches(command, @"(?ms)(?:^|[;&]\s*)\s*(?:cat\s*>\s*|tee\s+)([^\s<>]+)\s+<<-?['""]?([A-Za-z_][A-Za-z0-9_]*)['""]?[^\n]*\n(.*?)^\2\s*$"))
            { string path = m.Groups[1].Value.Trim('\'', '"'); Add(session, group, Path.GetFileName(path), path, m.Groups[3].Value, true, false, at); }
            foreach (Match m in Regex.Matches(command, @"(?ims)@(['""])\r?\n(.*?)^\1@\s*\|\s*(?:Set-Content|Add-Content|Out-File)\s+(?:(?:-LiteralPath|-FilePath|-Path)\s+)?(['""]?)([^\r\n'"";|]+?)\3(?=\s*(?:$|;|\||\r?\n))"))
            { string path = m.Groups[4].Value.Trim(); if (path != "") Add(session, group, Path.GetFileName(path), path, m.Groups[2].Value.TrimEnd('\r','\n'), true, false, at); }
        }
        private void AddPatch(string session, string group, string patch, DateTimeOffset at)
        {
            var files = Regex.Matches(patch, @"(?ms)^\*\*\* (?:Add|Update|Delete) File: ([^\r\n]+)\r?\n(.*?)(?=^\*\*\* (?:Add|Update|Delete) File:|^\*\*\* End Patch|\z)");
            foreach (Match file in files) { string path = file.Groups[1].Value.Trim(); Add(session, group, Path.GetFileName(path), path, file.Groups[2].Value.TrimEnd('\r', '\n'), true, true, at); }
        }
        private void ParseWrapper(string session, string group, string code, DateTimeOffset at)
        {
            var regex = new Regex(@"\btools\.(exec_command|apply_patch|write_stdin)\s*\("); int pos = 0;
            while (pos < code.Length)
            {
                Match match = regex.Match(code, pos); if (!match.Success) break;
                string tool = match.Groups[1].Value; pos = match.Index + match.Length;
                if (tool == "write_stdin") { var poll = Regex.Match(code.Substring(pos), @"^\s*\{\s*['""]?session_id['""]?\s*:\s*['""]?([0-9]+)"); if (poll.Success) Link(session, group, poll.Groups[1].Value); continue; }
                int begin = pos;
                if (tool == "exec_command") { Match field = Regex.Match(code.Substring(pos), @"^\s*\{[^}]*?\b(?:cmd|command)['""]?\s*:\s*"); if (!field.Success) continue; begin = pos + field.Length; }
                string literal = ReadLiteral(code, begin, out var next); if (literal == null) continue; pos = next;
                if (tool == "apply_patch") AddPatch(session, group, literal, at); else AddCommand(session, group, literal, "", at);
            }
        }
        private static string ReadLiteral(string source, int offset, out int next)
        {
            next = offset; while (next < source.Length && char.IsWhiteSpace(source[next])) next++;
            if (next >= source.Length || !"\"'`".Contains(source[next])) return null;
            char quote = source[next++]; var text = new StringBuilder();
            while (next < source.Length)
            {
                char c = source[next++]; if (c == quote) return text.ToString();
                if (c == '\\' && next < source.Length) { char e = source[next++]; text.Append(e == 'n' ? '\n' : e == 'r' ? '\r' : e == 't' ? '\t' : e); }
                else text.Append(c);
            }
            return text.ToString();
        }
        private void Link(string session, string group, string process)
        {
            if (process == "") return;
            if (!groups.TryGetValue(group, out var ids)) { ids = new List<string>(); groups[group] = ids; }
            foreach (var task in active.Values.Where(a => a.Session == session && a.ProcessId == process)) { if (!ids.Contains(task.Id)) ids.Add(task.Id); task.Phase = TaskPhase.Running; changed = true; }
        }
        private void GroupOutput(string session, string group, object output, DateTimeOffset at)
        {
            var tasks = Group(group).Where(active.ContainsKey).Select(id => active[id]).ToArray(); if (tasks.Length == 0) return;
            string text = output is string str ? str : string.Join("\n", A(output).Select(x => S(D(x), "text")));
            var results = new List<Dictionary<string, object>>();
            void Collect(object value) { if (value is Dictionary<string, object> d) { if (d.ContainsKey("output") && (d.ContainsKey("exit_code") || d.ContainsKey("session_id"))) results.Add(d); else if (d.ContainsKey("value")) Collect(d["value"]); } else foreach (var entry in A(value)) Collect(entry); }
            foreach (var part in output is string ? new[] { text } : A(output).Select(x => S(D(x), "text"))) { try { Collect(json.DeserializeObject(part)); } catch (ArgumentException) { } catch (InvalidOperationException) { } }
            var terminalTasks = tasks.Where(a => !a.IsFile).ToArray();
            if (results.Count > 0 && results.Count == terminalTasks.Length)
            {
                for (int i = 0; i < terminalTasks.Length; i++) { var task = terminalTasks[i]; var r = results[i]; task.Output = Bound(task.Output + S(r, "output")); string process = S(r, "session_id"); if (process != "") { task.ProcessId = process; task.Phase = TaskPhase.Waiting; } else Complete(task, Outcome(r), at, Exit(r)); }
                foreach (var task in tasks.Where(a => a.IsFile)) Complete(task, TaskPhase.Completed, at, null);
            }
            else
            {
                var process = Regex.Match(text, @"(?:Process running with session ID\s+|Script running with cell ID\s+)([A-Za-z0-9_:-]+)");
                foreach (var task in tasks)
                {
                    if (!task.IsFile) task.Output = Bound(task.Output + text);
                    if (!task.IsFile && process.Success) { task.ProcessId = process.Groups[1].Value; task.Phase = TaskPhase.Waiting; }
                    else { var exit = Regex.Match(text, @"(?:exited with code|exit code)\s+(-?\d+)", RegexOptions.IgnoreCase); int? code = exit.Success ? (int?)int.Parse(exit.Groups[1].Value) : null; Complete(task, code.HasValue && code != 0 ? TaskPhase.Failed : TaskPhase.Completed, at, code); }
                }
            }
            if (tasks.All(task => !active.ContainsKey(task.Id))) groups.Remove(group);
            changed = true;
        }
        private static int? Exit(Dictionary<string, object> obj) => int.TryParse(First(S(obj, "exit_code"), S(obj, "exitCode")), out var result) ? (int?)result : null;
        private static TaskPhase Outcome(Dictionary<string, object> item) { string status = S(item, "status"); return status == "failed" || Exit(item).GetValueOrDefault() != 0 ? TaskPhase.Failed : status == "cancelled" || status == "canceled" || status == "aborted" ? TaskPhase.Cancelled : TaskPhase.Completed; }
        private void HandleItem(string session, Dictionary<string, object> item, bool done, DateTimeOffset at)
        {
            string type = S(item, "type").Replace("_", "").ToLowerInvariant(), id = session + ":" + S(item, "id");
            if (type == "commandexecution")
            {
                string command = CommandValue(Get(item, "command")), output = First(S(item, "aggregated_output"), S(item, "aggregatedOutput")), process = First(S(item, "process_id"), S(item, "processId"));
                var task = active.Values.FirstOrDefault(a => a.Session == session && !a.IsFile && (a.Group == id || process != "" && a.ProcessId == process || command != "" && (a.Body == command || command.Contains(a.Body))));
                if (task == null && command != "" && !recentlyFinished.Any(a => a.Session == session && a.Body == command && Math.Abs((a.Finished - at).TotalSeconds) < 3)) task = Add(session, id, command.Split('\n')[0], S(item, "cwd"), command, false, false, at);
                if (task == null) return;
                if (output != "") task.Output = Bound(output);
                if (process != "") task.ProcessId = process;
                if (done) Complete(task, Outcome(item), at, Exit(item)); else changed = true;
            }
            else if (type == "filechange")
            {
                var changes = Get(item, "changes"); var dictionary = changes as Dictionary<string, object>;
                IEnumerable<Tuple<string, Dictionary<string, object>>> files = dictionary != null ? dictionary.Select(p => Tuple.Create(p.Key, D(p.Value))) : A(changes).Select(v => Tuple.Create(S(D(v), "path"), D(v)));
                foreach (var file in files)
                {
                    string path = file.Item1, diff = First(S(file.Item2, "unified_diff"), S(file.Item2, "diff")), content = First(diff, S(file.Item2, "content"));
                    var task = active.Values.FirstOrDefault(a => a.Session == session && a.IsFile && (a.Path == path || Path.GetFileName(a.Path) == Path.GetFileName(path)));
                    if (task == null && !recentlyFinished.Any(a => a.Session == session && a.IsFile && Path.GetFileName(a.Path) == Path.GetFileName(path) && Math.Abs((a.Finished - at).TotalSeconds) < 3)) task = Add(session, id, Path.GetFileName(path), path, content, true, diff != "", at);
                    if (task != null) { if (content != "") task.Body = content; if (done) Complete(task, Outcome(item), at, Exit(item)); else changed = true; }
                }
            }
        }
        private void Complete(Activity task, TaskPhase phase, DateTimeOffset at, int? exit)
        {
            if (!active.Remove(task.Id)) return;
            if (groups.TryGetValue(task.Group, out var ids) && ids.All(id => !active.ContainsKey(id))) groups.Remove(task.Group);
            task.Phase = phase; task.Finished = at; task.ExitCode = exit;
            recentlyFinished.Add(task);
            if (recentlyFinished.Count > 256) recentlyFinished.RemoveRange(0, recentlyFinished.Count - 256);
            if (at >= started.AddMilliseconds(-30)) completed.Add(task);
            if (at >= started.AddMinutes(-15)) history.Add(task);
            changed = true;
        }
    }
}
