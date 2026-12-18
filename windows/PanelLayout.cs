using System;
using System.Collections.Generic;
using System.Drawing;
using System.Linq;

namespace CodexLiveView
{
    internal sealed class LayoutRequest
    {
        public int Id;
        public Size Desired;
        public Rectangle Previous;
        public bool Growing, Focused, Completed;
    }
    internal sealed class LayoutResult
    {
        public Dictionary<int, Rectangle> Frames = new Dictionary<int, Rectangle>();
        public int? Retired;
    }
    internal static class PanelLayout
    {
        public static Size BaseSize(Activity activity)
        {
            string[] lines = (activity.Body + "\n" + activity.Output).Split('\n');
            int columns = lines.Take(180).Max(l => Math.Min(82, l.Replace("\t", "    ").Length));
            return new Size((int)(Math.Min(390, Math.Max(280, columns * 6.4 + (activity.IsFile ? 65 : 48))) * 1.15),
                            (int)(Math.Min(205, Math.Max(142, Math.Min(lines.Length, 10) * 13 + 75)) * 1.15));
        }
        public static Size DesiredSize(Activity activity, bool focused)
        {
            Size baseSize = BaseSize(activity);
            if (!activity.Active && !focused) return baseSize;
            string[] lines = (activity.IsFile ? activity.Body : activity.Output).Split('\n').Where(l => !l.StartsWith("Script running with cell ID") && !l.StartsWith("Wall time") && l != "Output:").ToArray();
            int longest = lines.Length == 0 ? 0 : lines.Skip(Math.Max(0, lines.Length - 180)).Max(l => l.Replace("\t", "    ").Length);
            double w = Math.Min(baseSize.Width * 3, Math.Max(baseSize.Width * (focused ? 1.4 : 1), longest * 7.4 + (activity.IsFile ? 68 : 30)));
            double h = Math.Min(baseSize.Height * 3, Math.Max(baseSize.Height * (focused ? 1.45 : 1), Math.Min(lines.Length, 40) * 18 + 62));
            double scale = Math.Min(1, Math.Sqrt(3d * baseSize.Width * baseSize.Height / (w * h)));
            return new Size((int)Math.Max(baseSize.Width, w * scale), (int)Math.Max(baseSize.Height, h * scale));
        }
        private static Size Bounded(Size size, Rectangle screen) => new Size(Math.Min(size.Width, Math.Min(680, (int)(screen.Width * .48))), Math.Min(size.Height, Math.Min(420, (int)(screen.Height * .48))));
        public static LayoutResult ArrangeForGrowth(IList<LayoutRequest> requests, Rectangle[] screens, Rectangle[] occupied)
        {
            var original = Arrange(requests, screens, occupied);
            var growing = requests.Where(r => r.Growing && !r.Completed).ToArray();
            double Deficit(LayoutRequest request, Dictionary<int, Rectangle> frames)
            {
                if (!frames.TryGetValue(request.Id, out var frame)) return 2;
                var screen = screens.FirstOrDefault(s => s.Contains(frame.Location)); if (screen.IsEmpty) return 2;
                var target = Bounded(request.Desired, Rectangle.Inflate(screen, -6, -6));
                return Math.Max(0, 1 - (double)frame.Width / Math.Max(1, target.Width)) + Math.Max(0, 1 - (double)frame.Height / Math.Max(1, target.Height));
            }
            double deficit = growing.Sum(r => Deficit(r, original));
            if (deficit > .04)
            {
                foreach (var finished in requests.Where(r => r.Completed && !r.Focused))
                {
                    var test = Arrange(requests.Where(r => r.Id != finished.Id).ToArray(), screens, occupied);
                    if (deficit - growing.Sum(r => Deficit(r, test)) <= .04) continue;
                    bool improves = growing.Any(r => original.ContainsKey(r.Id) && test.ContainsKey(r.Id) && (test[r.Id].Width > original[r.Id].Width + 8 || test[r.Id].Height > original[r.Id].Height + 8));
                    bool retains = growing.All(r => original.ContainsKey(r.Id) && test.ContainsKey(r.Id) && test[r.Id].Width >= original[r.Id].Width - 4 && test[r.Id].Height >= original[r.Id].Height - 4);
                    if (improves && retains) return new LayoutResult { Frames = test, Retired = finished.Id };
                }
            }
            return new LayoutResult { Frames = original };
        }
        public static Dictionary<int, Rectangle> Arrange(IList<LayoutRequest> requests, Rectangle[] screens, Rectangle[] occupied)
        {
            var result = new Dictionary<int, Rectangle>(); if (requests.Count == 0 || screens.Length == 0) return result;
            var remaining = requests.OrderByDescending(r => r.Focused).ThenByDescending(r => r.Growing).ThenBy(r => r.Id).ToList();
            var scale = Math.Max(.70, 1 - (requests.Count - 1) * .06);
            for (int screenIndex = 0; screenIndex < screens.Length && remaining.Count > 0; screenIndex++)
            {
                Rectangle area = Rectangle.Inflate(screens[screenIndex], -6, -6); if (area.Width < 4 || area.Height < 4) continue;
                var best = new Dictionary<int, Rectangle>();
                var factors = new[] { 1d, .85, .70, .55, 0d };
                var growthFactors = new[] { 1d, .85, .70, .55, 0d };
                foreach (double growth in growthFactors)
                {
                    foreach (double normal in factors)
                    {
                        var frames = new Dictionary<int, Rectangle>();
                        foreach (var request in remaining)
                        {
                            var desired = Bounded(request.Desired, area);
                            bool priority = request.Growing || request.Focused;
                            var factor = priority ? growth : normal * scale;
                            int width = Math.Max(Math.Min(desired.Width, 225), (int)(desired.Width * factor));
                            int height = Math.Max(Math.Min(desired.Height, 130), (int)(desired.Height * factor));
                            var frame = Place(area, width, height, frames.Values.ToArray(), occupied, request.Previous);
                            if (!frame.IsEmpty) frames[request.Id] = frame;
                        }
                        if (frames.Count > best.Count) best = frames;
                        if (best.Count == remaining.Count) break;
                    }
                    if (best.Count == remaining.Count) break;
                }
                if (screenIndex == screens.Length - 1 && best.Count < remaining.Count)
                {
                    best.Clear(); int cols = Math.Max(1, Math.Min(remaining.Count, (int)Math.Ceiling(Math.Sqrt(remaining.Count * (double)area.Width / area.Height * .58))));
                    int rows = (remaining.Count + cols - 1) / cols, gap = 6;
                    var size = Bounded(new Size(Math.Min(225, (area.Width - gap * (cols - 1)) / cols), Math.Min(130, (area.Height - gap * (rows - 1)) / rows)), area);
                    for (int i = 0; i < remaining.Count; i++) best[remaining[i].Id] = new Rectangle(area.Right - (i % cols + 1) * size.Width - i % cols * gap, area.Top + (i / cols) * (size.Height + gap), size.Width, size.Height);
                }
                foreach (var item in best) result[item.Key] = item.Value; remaining.RemoveAll(r => best.ContainsKey(r.Id));
            }
            return result;
        }
        private static Rectangle Place(Rectangle area, int width, int height, Rectangle[] placed, Rectangle[] occupied, Rectangle previous)
        {
            if (width <= 0 || height <= 0 || width > area.Width || height > area.Height) return Rectangle.Empty;
            const int gap = 9; var xs = new HashSet<int> { area.Left, area.Right - width, area.Left + (area.Width - width) / 2 };
            var ys = new HashSet<int> { area.Top, area.Bottom - height, area.Top + (area.Height - height) / 2 };
            foreach (var box in placed.Concat(occupied).Where(r => r.IntersectsWith(area))) { xs.Add(box.Left - width - gap); xs.Add(box.Right + gap); ys.Add(box.Top - height - gap); ys.Add(box.Bottom + gap); }
            if (!previous.IsEmpty) { xs.Add(previous.X); ys.Add(previous.Y); }
            Rectangle best = Rectangle.Empty; double score = double.MaxValue;
            foreach (int rawX in xs.OrderByDescending(x => x)) foreach (int rawY in ys.OrderBy(y => y))
            {
                int x = Math.Max(area.Left, Math.Min(area.Right - width, rawX)), y = Math.Max(area.Top, Math.Min(area.Bottom - height, rawY));
                var frame = new Rectangle(x, y, width, height); if (placed.Any(p => Rectangle.Inflate(p, gap / 2, gap / 2).IntersectsWith(frame))) continue;
                int edge = Math.Min(Math.Min(x - area.Left, area.Right - frame.Right), Math.Min(y - area.Top, area.Bottom - frame.Bottom));
                double overlap = occupied.Sum(o => { Rectangle hit = Rectangle.Intersect(o, frame); return (double)hit.Width * hit.Height; });
                double move = previous.IsEmpty ? 0 : Math.Abs(previous.X - x) + Math.Abs(previous.Y - y);
                double cost = overlap / (width * (double)height) * 10000 + edge * .9 + (area.Right - frame.Right) * .045 + (y - area.Top) * .02 + move * .12;
                if (cost < score) { best = frame; score = cost; }
            }
            return best;
        }
    }
}
