using System;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using System.IO;

namespace CodexLiveView
{
    /// <summary>Creates showcase images from the real Windows task renderer using entirely synthetic data.</summary>
    internal static class DemoCapture
    {
        private static Activity Task(string name,string body,string output, bool file=false,TaskPhase phase=TaskPhase.Running)
        {return new Activity{Id=name,Name=name,Root="demo",Body=body,Output=output,IsFile=file,IsDiff=file,Phase=phase,Began=DateTimeOffset.UtcNow.AddSeconds(-4),Finished=DateTimeOffset.UtcNow,ExitCode=phase==TaskPhase.Completed?(int?)0:null};}
        private static void Label(Graphics g,string s,float size,Color color,int x,int y,FontStyle style=FontStyle.Regular){using(var font=new Font("Segoe UI",size,style,GraphicsUnit.Pixel))using(var brush=new SolidBrush(color))g.DrawString(s,font,brush,x,y);}
        private static void Panel(Graphics g,Rectangle r,Activity task){using(var brush=new SolidBrush(Color.FromArgb(55,0,0,0)))g.FillRectangle(brush,new Rectangle(r.X+5,r.Y+7,r.Width,r.Height));TaskRenderer.Paint(g,r,task,task.DisplayContent.Length);}
        private static Bitmap Canvas(int width,int height,out Graphics g,string title,string subtitle)
        {
            var bitmap=new Bitmap(width,height,PixelFormat.Format32bppArgb);g=Graphics.FromImage(bitmap);g.SmoothingMode=SmoothingMode.AntiAlias;
            using(var brush=new LinearGradientBrush(new Rectangle(0,0,width,height),Palette.Hex(0x121C2E),Palette.Hex(0x080D15),35))g.FillRectangle(brush,0,0,width,height);
            Label(g,"CODEX LIVE VIEW",20,Palette.Hex(0x56E2B8),48,36,FontStyle.Bold);Label(g,title,37,Palette.Ink,48,68,FontStyle.Bold);Label(g,subtitle,18,Palette.Muted,49,120);return bitmap;
        }
        private static void Save(Bitmap bitmap, Graphics graphics, string path){graphics.Dispose();bitmap.Save(path,ImageFormat.Png);bitmap.Dispose();}
        public static void Generate(string directory)
        {
            Directory.CreateDirectory(directory);
            var code=Task("Frontend", "+ export function statusView(task) {\n+   const state = task.status;\n+   return {\n+     id: task.id,\n+     label: 'Working',\n+     phase: state\n+   };\n+ }\n", "",true);
            var build=Task("Build", "dotnet build -c Release", "Determining projects to restore...\nBuild succeeded.\n0 Warning(s)\n0 Error(s)",phase:TaskPhase.Completed);
            var tests=Task("Tests", "swift test", "Test Suite 'LiveCoreTests' started.\nAll tests passed.\nValidation complete.",phase:TaskPhase.Completed);
            var remote=Task("Deploy", "ssh staging.example.invalid", "Connecting to staging…\nWaiting for remote feedback",phase:TaskPhase.Waiting);
            var bitmap=Canvas(1440,900,out var g,"See the work as it happens.","Real agent activity, lightweight floating windows, independent of the coding interface.");
            using(var b=new SolidBrush(Palette.Hex(0xE6EAF0)))g.FillRectangle(b,420,193,600,660);
            Label(g,"AGENT CONVERSATION",18,Palette.Hex(0x485465),446,214,FontStyle.Bold);Label(g,"Implement the new status viewer",23,Palette.Hex(0x263548),446,269,FontStyle.Bold);Label(g,"I’m updating the source files and validating the build.\nSeveral independent tasks are executing in parallel.",17,Palette.Hex(0x536078),446,311);Label(g,"•  Reading source files\n\n•  Editing source code\n\n•  Running automated checks",18,Palette.Hex(0x536078),446,410);
            Label(g,"Illustrative conversation · synthetic data",14,Palette.Hex(0x536078),446,809);
            Panel(g,new Rectangle(33,176,377,300),code);Panel(g,new Rectangle(32,491,377,227),tests);Panel(g,new Rectangle(1035,176,375,233),build);Panel(g,new Rectangle(1035,425,375,220),remote);
            Label(g,"Persistent, reusable task windows • Edge-aware placement • Real status",16,Palette.Muted,48,865);Save(bitmap,g,Path.Combine(directory,"desktop-overview.png"));

            bitmap=Canvas(1280,760,out g,"Code meets terminal.","One coherent workspace for file edits, commands and real completion states.");
            Panel(g,new Rectangle(48,210,570,360),code);Panel(g,new Rectangle(648,210,580,300),build);Panel(g,new Rectangle(648,533,580,180),remote);
            Label(g,"Syntax-aware source preview",20,Palette.Ink,48,591,FontStyle.Bold);Label(g,"Line numbers, source indentation and diff coloring.",16,Palette.Muted,48,624);Save(bitmap,g,Path.Combine(directory,"code-and-terminal.png"));

            bitmap=Canvas(1280,760,out g,"Present your work with confidence.","Common passwords, tokens and private keys are masked before they reach the UI.");
            var redactor=new SecretRedactor();string raw="export API_KEY=example-secret-2026\nssh -i /example/demo-private.pem staging.example.invalid";string output="PASSWORD=preview-fixture-2026\nACCESS_TOKEN=preview-token-2026\nAuthentication ready";redactor.Learn(raw);redactor.Learn(output);
            var privacy=Task("Privacy",redactor.MaskText(raw),redactor.MaskText(output),phase:TaskPhase.Completed);
            Panel(g,new Rectangle(48,204,690,345),privacy);Panel(g,new Rectangle(765,204,465,278),tests);
            Label(g,"01   Parameters remain visible",22,Palette.Ink,50,576,FontStyle.Bold);Label(g,"02   Sensitive values appear as ********",22,Palette.Ink,50,614,FontStyle.Bold);Label(g,"03   History and copied text use the same filtered snapshot",20,Palette.Muted,50,654);
            Label(g,"Synthetic demonstration values",15,Palette.Muted,765,510);Save(bitmap,g,Path.Combine(directory,"privacy-and-status.png"));
        }
    }
}
