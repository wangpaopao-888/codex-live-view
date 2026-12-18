using System;
using System.Collections.Generic;
using System.Globalization;
using System.Linq;
using System.Text.RegularExpressions;

namespace CodexLiveView
{
    internal enum TaskPhase { Running, Waiting, Completed, Failed, Cancelled }

    internal sealed class Activity
    {
        public string Id = "", Session = "", Group = "", Root = "", Name = "Codex", Title = "", Path = "", Body = "", Output = "", ProcessId = "";
        public bool IsFile, IsDiff;
        public TaskPhase Phase = TaskPhase.Running;
        public DateTimeOffset Began = DateTimeOffset.UtcNow, Finished;
        public int? ExitCode;
        public bool Active => Phase == TaskPhase.Running || Phase == TaskPhase.Waiting;
        public Activity Copy() => (Activity)MemberwiseClone();
        public string Type
        {
            get
            {
                if (IsFile) return "代码";
                if (Regex.IsMatch(Body, @"(?i)\bssh(?:\.exe)?\s")) return "SSH";
                if (Regex.IsMatch(Body, @"(?i)\b(?:scp|sftp)\s")) return "SCP";
                if (Regex.IsMatch(Body, @"(?i)\b(?:curl|wget|Invoke-WebRequest)\b")) return "HTTP";
                if (Regex.IsMatch(Body, @"(?i)\b(?:git|gh)\s")) return "Git";
                if (Regex.IsMatch(Body, @"(?i)\b(?:pytest|vitest|jest|(?:swift|dotnet|go|cargo|npm|pnpm|yarn)\s+test)\b")) return "测试";
                if (Regex.IsMatch(Body, @"(?i)\b(?:build|swiftc|tsc|msbuild|make|cmake|gcc|webpack)\b")) return "编译";
                return "终端";
            }
        }
        public string Status => Phase == TaskPhase.Waiting ? "等待反馈" : Phase == TaskPhase.Completed ? (IsFile ? "编辑结束" : "运行结束") : Phase == TaskPhase.Failed ? "运行失败" : Phase == TaskPhase.Cancelled ? "已中止" : IsFile ? "编辑中" : "运行中";
        public string ShortName
        {
            get { var text = new StringInfo(Name ?? "Codex"); return text.LengthInTextElements > 5 ? text.SubstringByTextElements(0, 5) + "...." : text.String; }
        }
        public string DisplayContent => IsFile ? Body : "❯  " + Body + (string.IsNullOrEmpty(Output) ? "" : "\n\nOUTPUT\n" + Output);
        public string Metrics => Active ? (Phase == TaskPhase.Waiting ? "WAITING · LIVE" : "LIVE") : ((ExitCode.HasValue ? "EXIT " + ExitCode.Value + " · " : "") + Math.Max(0, (Finished - Began).TotalSeconds).ToString("0.00", CultureInfo.InvariantCulture) + "s");
    }

    internal sealed class Batch
    {
        public List<Activity> Active = new List<Activity>();
        public List<Activity> Completed = new List<Activity>();
        public List<Activity> History = new List<Activity>();
        public HashSet<string> EndedRoots = new HashSet<string>();
    }

    internal sealed class BoardSlot
    {
        public int Id;
        public Activity Task;
        public DateTimeOffset? CloseAt;
    }

    internal sealed class Board
    {
        public int Limit = 6;
        public int Pending { get; private set; }
        public readonly Dictionary<int, BoardSlot> Slots = new Dictionary<int, BoardSlot>();
        public readonly List<Activity> History = new List<Activity>();
        private readonly HashSet<string> seen = new HashSet<string>();
        private readonly HashSet<string> ended = new HashSet<string>();

        public void Receive(Batch batch)
        {
            ended.UnionWith(batch.EndedRoots);
            foreach (var item in batch.History.Concat(batch.Completed))
            {
                History.RemoveAll(a => a.Id == item.Id);
                History.Add(item);
            }
            History.Sort((a, b) => b.Finished.CompareTo(a.Finished));
            if (History.Count > 40) History.RemoveRange(40, History.Count - 40);
            var updates = batch.Active.Concat(batch.Completed).GroupBy(a => a.Id).ToDictionary(g => g.Key, g => g.Last());
            foreach (var slot in Slots.Values)
            {
                if (updates.TryGetValue(slot.Task.Id, out var update)) slot.Task = update;
                if (ended.Contains(slot.Task.Root) && !slot.CloseAt.HasValue) slot.CloseAt = DateTimeOffset.UtcNow.AddMilliseconds(800);
            }
            var used = new HashSet<int>();
            var active = batch.Active.Where(a => !ended.Contains(a.Root)).OrderBy(a => a.Began).ToArray();
            foreach (var item in active)
                if (!Slots.Values.Any(s => s.Task.Id == item.Id)) Assign(item, used);
            Pending = active.Count(a => !Slots.Values.Any(s => s.Task.Id == a.Id));
            if (Pending == 0)
                foreach (var item in batch.Completed.Where(a => !seen.Contains(a.Id)).OrderBy(a => a.Finished)) Assign(item, used);
            if (seen.Count > 8192) { seen.Clear(); foreach (var slot in Slots.Values) seen.Add(slot.Task.Id); }
            if (ended.Count > 8192) ended.Clear();
        }

        private void Assign(Activity task, HashSet<int> used)
        {
            var available = Slots.Values.Where(s => !s.Task.Active && !used.Contains(s.Id)).ToArray();
            var same = available.Where(s => s.Task.Root == task.Root && !s.CloseAt.HasValue).OrderBy(s => s.Id).FirstOrDefault();
            int id;
            if (same != null) id = same.Id;
            else if (Slots.Count < Limit) id = Enumerable.Range(0, 6).First(i => !Slots.ContainsKey(i));
            else if (available.Length > 0) id = available.OrderBy(s => s.Task.Finished).First().Id;
            else return;
            Slots[id] = new BoardSlot { Id = id, Task = task, CloseAt = ended.Contains(task.Root) ? (DateTimeOffset?)DateTimeOffset.UtcNow.AddMilliseconds(800) : null };
            used.Add(id); seen.Add(task.Id);
        }

        public bool Retire(int id)
        {
            if (!Slots.TryGetValue(id, out var slot) || slot.Task.Active) return false;
            return Slots.Remove(id);
        }

        public void Expire() { foreach (var id in Slots.Where(p => p.Value.CloseAt <= DateTimeOffset.UtcNow).Select(p => p.Key).ToArray()) Slots.Remove(id); }
        public void SetLimit(int value)
        {
            Limit = Math.Max(1, Math.Min(6, value));
            foreach (var slot in Slots.Values.OrderByDescending(s => s.Task.Active).ThenByDescending(s => s.Task.Finished).Skip(Limit).ToArray()) Slots.Remove(slot.Id);
        }
    }
}
