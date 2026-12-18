using System;
using System.IO;
using System.Linq;
using System.Threading;
using System.Windows.Forms;

namespace CodexLiveView
{
    internal static class Program
    {
        [STAThread]
        private static int Main(string[] args)
        {
            Application.EnableVisualStyles();
            Application.SetCompatibleTextRenderingDefault(false);
            if (args.Contains("--self-test"))
            {
                try { SelfTests.Run(); Console.WriteLine("All Windows self-tests passed."); return 0; }
                catch (Exception e) { Console.Error.WriteLine(e); File.WriteAllText("self-test-failure.txt",e.ToString()); return 1; }
            }
            int capture = Array.IndexOf(args,"--capture");
            if (capture >= 0 && capture+1 < args.Length) { DemoCapture.Generate(args[capture+1]); return 0; }
            string home = Environment.GetEnvironmentVariable("CODEX_HOME");
            if (string.IsNullOrWhiteSpace(home)) home=Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile),".codex");
            using (var instance = new Mutex(true, @"Local\Free.CodexLiveView", out var first))
            {
                if (!first) return 0;
                Application.Run(new WindowsApp(home));
            }
            return 0;
        }
    }
}
