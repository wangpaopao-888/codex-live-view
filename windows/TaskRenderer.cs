using System;
using System.Collections.Generic;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Text;
using System.Linq;
using System.Text.RegularExpressions;

namespace CodexLiveView
{
    internal static class Palette
    {
        public static Color Hex(int rgb) => Color.FromArgb((rgb >> 16) & 255, (rgb >> 8) & 255, rgb & 255);
        public static readonly Color Ink = Hex(0xE8EDF8), Muted = Hex(0x91A1BD), Quiet = Hex(0x667892), File = Hex(0x56E2B8), Error = Hex(0xFF849B), Amber = Hex(0xF1C27C);
        public static Color Accent(Activity task) => task.Type == "代码" ? File : task.Type == "编译" ? Hex(0x73D6EE) : task.Type == "测试" ? Hex(0xA8DE93) : task.Type == "Git" ? Hex(0xC7A9F5) : task.Type == "SSH" || task.Type == "HTTP" || task.Type == "SCP" ? Hex(0xFFA481) : Amber;
        public static Color State(Activity task) => task.Phase == TaskPhase.Failed ? Error : task.Phase == TaskPhase.Completed ? File : task.Phase == TaskPhase.Waiting || task.Phase == TaskPhase.Cancelled ? Amber : Accent(task);
    }

    /// The same renderer paints live forms and reproducible sample screenshots.
    internal static class TaskRenderer
    {
        private static readonly Regex Tokens = new Regex(@"//[^\r\n]*|#[^\r\n]*|\""(?:\\.|[^\""\\])*\""|'(?:\\.|[^'\\])*'|\b(?:import|from|class|struct|func|function|def|let|var|const|return|if|else|for|while|try|catch|new|async|await|public|private|export|interface|using|namespace|select|where|true|false|null)\b|\b\d+(?:\.\d+)?\b|\b[A-Z][A-Za-z0-9_]+\b", RegexOptions.Compiled);
        private static readonly Font Mono = new Font("Consolas", 10.5f, FontStyle.Regular, GraphicsUnit.Point);
        private static readonly Font Heading = new Font("Segoe UI", 10f, FontStyle.Bold, GraphicsUnit.Point);
        private static readonly Font Meta = new Font("Segoe UI", 9f, FontStyle.Regular, GraphicsUnit.Point);
        private static readonly Font Tiny = new Font("Consolas", 8.5f, FontStyle.Regular, GraphicsUnit.Point);
        private static readonly StringFormat Format = new StringFormat(StringFormat.GenericTypographic) { FormatFlags = StringFormatFlags.MeasureTrailingSpaces | StringFormatFlags.NoWrap };
        public static int LineHeight = 18;
        private sealed class Row { public int Line; public string Text; }

        private static GraphicsPath Rounded(Rectangle r, int radius)
        {
            var path = new GraphicsPath(); int d = radius * 2;
            if (r.Width < d || r.Height < d) { path.AddRectangle(r); return path; }
            path.AddArc(r.X,r.Y,d,d,180,90); path.AddArc(r.Right-d,r.Y,d,d,270,90); path.AddArc(r.Right-d,r.Bottom-d,d,d,0,90); path.AddArc(r.X,r.Bottom-d,d,d,90,90); path.CloseFigure(); return path;
        }
        private static void Fill(Graphics g, Color color, Rectangle r) { using (var b = new SolidBrush(color)) g.FillRectangle(b,r); }
        private static void Text(Graphics g, string value, Font font, Color color, float x, float y)
        { using (var b = new SolidBrush(color)) g.DrawString(value ?? "", font, b, x, y, Format); }
        private static float Width(Graphics g, string text, Font font) => g.MeasureString(text, font, int.MaxValue, Format).Width;
        private static string Truncate(Graphics g, string text, Font font, float width)
        {
            if (width <= 0) return ""; if (Width(g,text,font) <= width) return text;
            while (text.Length > 0 && Width(g,text + "…",font) > width) text = text.Substring(0,text.Length-1);
            return text.Length > 0 ? text + "…" : "";
        }
        private static List<Row> Rows(Activity task, int count, int columns)
        {
            string text = task.DisplayContent; text = text.Substring(0, Math.Min(count, text.Length));
            var rows = new List<Row>(); int line = 1;
            foreach (string raw in text.Replace("\r\n", "\n").Split('\n'))
            {
                string value = raw.Replace("\t", "    ");
                if (task.IsFile || value.Length <= columns) rows.Add(new Row { Line=line, Text=value });
                else for(int i=0;i<value.Length;i+=columns) rows.Add(new Row { Line=line, Text=value.Substring(i,Math.Min(columns,value.Length-i)) });
                line++;
            }
            return rows;
        }
        private static Color TokenColor(string value)
        {
            if (value.StartsWith("//") || value.StartsWith("#")) return Palette.Hex(0x7588A5);
            if (value.StartsWith("\"") || value.StartsWith("'")) return Palette.Hex(0x9CE2AC);
            if (char.IsDigit(value[0])) return Palette.Hex(0xF6C78A);
            if (char.IsUpper(value[0])) return Palette.Hex(0x75D7F2);
            return Palette.Hex(0xC5A3FF);
        }

        public static void Paint(Graphics g, Rectangle bounds, Activity task, int revealCount, int scrollFromEnd = 0, int horizontal = 0, bool hover = false)
        {
            if (bounds.Width < 20 || bounds.Height < 20) return;
            var prior = g.Save(); g.SmoothingMode = SmoothingMode.AntiAlias; g.TextRenderingHint = TextRenderingHint.ClearTypeGridFit;
            var background = task.IsFile ? Palette.Hex(0x101826) : Palette.Hex(0x151411);
            var header = task.IsFile ? Palette.Hex(0x151E2D) : Palette.Hex(0x221E18);
            var footer = task.IsFile ? Palette.Hex(0x0B101B) : Palette.Hex(0x1B1813);
            var border = task.IsFile ? Palette.Hex(0x27354B) : Palette.Hex(0x443A2E);
            var ink = task.IsFile ? Palette.Ink : Palette.Hex(0xF5EEE3);
            var accent = Palette.Accent(task); var state = Palette.State(task);
            using (var path = Rounded(new Rectangle(bounds.X,bounds.Y,bounds.Width-1,bounds.Height-1),10))
            {
                using (var brush = new SolidBrush(background)) g.FillPath(brush,path);
                g.SetClip(path);
                Fill(g,header,new Rectangle(bounds.X,bounds.Y,bounds.Width,28));
                Fill(g,accent,new Rectangle(bounds.X+1,bounds.Y+3,3,22));
                Fill(g,border,new Rectangle(bounds.X,bounds.Y+28,bounds.Width,1));
                string icon = task.IsFile ? "</>" : "›_";
                Text(g,icon,Tiny,accent,bounds.X+10,bounds.Y+7);
                float stateWidth = Width(g,task.Status,Meta)+18;
                float tx = bounds.X+37, end = bounds.Right-stateWidth-10;
                string name = Truncate(g, task.ShortName, Heading, Math.Max(20,end-tx-25));
                Text(g,name,Heading,ink,tx,bounds.Y+5);
                float next = tx+Width(g,name,Heading)+8;
                Text(g,Truncate(g,"· " + task.Type,Meta,end-next),Meta,Palette.Muted,next,bounds.Y+6);
                using (var b = new SolidBrush(state)) g.FillEllipse(b,bounds.Right-stateWidth-5,bounds.Y+11,7,7);
                Text(g,task.Status,Meta,state,bounds.Right-stateWidth+5,bounds.Y+6);
                int footerHeight = 23, contentY = bounds.Y+34, contentBottom = bounds.Bottom-footerHeight-4;
                int gutter = task.IsFile ? 36 : 0;
                var bodyRect = new Rectangle(bounds.X+1,contentY,bounds.Width-2,Math.Max(1,contentBottom-contentY));
                g.SetClip(bodyRect);
                float cell = Width(g,"0",Mono); int columns = Math.Max(8,(int)((bodyRect.Width-gutter-22)/cell));
                var rows = Rows(task,revealCount,columns); int visible = Math.Max(1,bodyRect.Height/LineHeight);
                int start = Math.Max(0,rows.Count-visible-Math.Max(0,scrollFromEnd));
                for (int i=start;i<Math.Min(rows.Count,start+visible+1);i++)
                {
                    var row = rows[i]; int y=contentY+(i-start)*LineHeight; string line=row.Text;
                    if (task.IsFile)
                    {
                        if (task.IsDiff && (line.StartsWith("+") || line.StartsWith("-"))) Fill(g,Color.FromArgb(26,line[0]=='+'?Palette.File:Palette.Error),new Rectangle(bodyRect.X,y,bodyRect.Width,LineHeight));
                        Text(g,row.Line.ToString(),Tiny,Palette.Quiet,bounds.X+8,y+2);
                    }
                    if (i == rows.Count-1 && task.Active && task.IsFile) Fill(g,Color.FromArgb(20,accent),new Rectangle(bodyRect.X+gutter,y,bodyRect.Width-gutter,LineHeight));
                    float x0=bounds.X+12+gutter-horizontal*cell; int position=0;
                    foreach (Match token in Tokens.Matches(line))
                    {
                        if (token.Index>position) Text(g,line.Substring(position,token.Index-position),Mono,ink,x0+position*cell,y);
                        Text(g,token.Value,Mono,TokenColor(token.Value),x0+token.Index*cell,y); position=token.Index+token.Length;
                    }
                    if (position<line.Length) Text(g,line.Substring(position),Mono,ink,x0+position*cell,y);
                    if (i==rows.Count-1 && revealCount<task.DisplayContent.Length) Fill(g,accent,new Rectangle((int)(x0+line.Length*cell),y+1,2,15));
                }
                g.SetClip(path);
                Fill(g,footer,new Rectangle(bounds.X,bounds.Bottom-footerHeight,bounds.Width,footerHeight));
                using(var b=new SolidBrush(accent)) g.FillEllipse(b,bounds.X+10,bounds.Bottom-15,6,6);
                Text(g,Truncate(g,"LOCAL · "+task.ShortName,Tiny,bounds.Width*.42f),Tiny,Palette.Muted,bounds.X+22,bounds.Bottom-18);
                if (hover)
                {
                    Text(g,"[展开]  [复制]  [详情]",Meta,Palette.Muted,bounds.Right-150,bounds.Bottom-18);
                }
                else Text(g,task.Metrics,Tiny,state,bounds.Right-Width(g,task.Metrics,Tiny)-10,bounds.Bottom-18);
                g.ResetClip(); using(var pen=new Pen(border)) g.DrawPath(pen,path);
            }
            g.Restore(prior);
        }
    }
}
