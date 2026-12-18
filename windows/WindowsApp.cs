using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.Linq;
using System.Runtime.InteropServices;
using System.Windows.Forms;
using Microsoft.Win32;

namespace CodexLiveView
{
    internal sealed class TaskWindow : Form
    {
        private readonly Timer animation = new Timer { Interval = 33 };
        private readonly ToolTip tip = new ToolTip();
        private readonly Stopwatch clock = Stopwatch.StartNew();
        private Activity task;
        private int reveal, scroll, horizontal;
        private Rectangle from, target;
        private double began, duration;
        private bool entering, exiting, hovering, moving;
        private System.Threading.Timer exitDeadline;
        private int exitGeneration;
        public event Action ExpandRequested, DetailRequested;
        public Rectangle Target => target;
        public bool Exiting => exiting;
        public TaskWindow(Activity initial)
        {
            task=initial; FormBorderStyle=FormBorderStyle.None; ShowInTaskbar=false; TopMost=true; StartPosition=FormStartPosition.Manual; DoubleBuffered=true; BackColor=Palette.Hex(0x101826); Text=initial.Name;
            SetStyle(ControlStyles.AllPaintingInWmPaint|ControlStyles.UserPaint|ControlStyles.OptimizedDoubleBuffer,true);
            animation.Tick += (_,__) => Advance(); tip.SetToolTip(this, Tooltip(initial));
        }
        private static string Tooltip(Activity a) => a.Name + " · " + a.Type + " · " + a.Status + "\n" + a.Title + "\n" + a.Path;
        protected override bool ShowWithoutActivation => true;
        protected override CreateParams CreateParams { get { var cp=base.CreateParams; cp.ExStyle|=0x80|0x08000000; return cp; } }
        public void Present(Activity value)
        {
            string old=task.DisplayContent, content=value.DisplayContent; bool replacement=task.Id!=value.Id;
            if (replacement) { reveal=0; scroll=0; horizontal=0; }
            else if (old!=content) { int i=0; while(i<old.Length&&i<content.Length&&old[i]==content[i])i++; reveal=Math.Min(reveal,i); }
            if(exiting){ exiting=false; moving=false; target=Rectangle.Empty; Opacity=1; exitGeneration++; exitDeadline?.Dispose(); exitDeadline=null; }
            task=value; Text=value.Name; tip.SetToolTip(this,Tooltip(value)); Invalidate();
            if(reveal<content.Length)animation.Start();
        }
        public void Place(Rectangle frame)
        {
            if(frame.IsEmpty || (target==frame&&!exiting))return; target=frame;
            if(!Visible){ from=new Rectangle(frame.X+frame.Width/2,frame.Y+frame.Height/2,1,1); Bounds=from; Opacity=.05; entering=true; Show(); }
            else { from=Bounds; entering=false; }
            began=clock.Elapsed.TotalMilliseconds;duration=entering?200:180; moving=true; animation.Start();
        }
        public void Dismiss()
        {
            if(exiting)return; exiting=true; entering=false; moving=true; from=Bounds; began=clock.Elapsed.TotalMilliseconds;duration=200; animation.Start();
            int generation=++exitGeneration;
            exitDeadline?.Dispose();
            exitDeadline=new System.Threading.Timer(_=>
            {
                try { BeginInvoke((Action)(()=>{if(exiting&&exitGeneration==generation)FinishDismiss();})); }
                catch(InvalidOperationException) { }
            },null,200,System.Threading.Timeout.Infinite);
        }
        private void FinishDismiss()
        {
            if(!exiting||IsDisposed)return;
            animation.Stop();exitDeadline?.Dispose();exitDeadline=null;moving=false;Hide();Close();
        }
        private void Advance()
        {
            bool dirty=false;
            if(moving)
            {
                double p=Math.Min(1,(clock.Elapsed.TotalMilliseconds-began)/duration), eased=1-Math.Pow(1-p,3);
                var dest=exiting?new Rectangle(from.X+from.Width/2,from.Y+from.Height/2,1,1):target;
                Bounds=new Rectangle((int)(from.X+(dest.X-from.X)*eased),(int)(from.Y+(dest.Y-from.Y)*eased),Math.Max(1,(int)(from.Width+(dest.Width-from.Width)*eased)),Math.Max(1,(int)(from.Height+(dest.Height-from.Height)*eased)));
                if(entering||exiting)Opacity=exiting?Math.Max(.05,1-eased):Math.Max(.05,eased);
                if(p>=1){moving=false;if(exiting){FinishDismiss();return;}Bounds=target;Opacity=1;entering=false;} dirty=true;
            }
            int length=task.DisplayContent.Length;
            if(reveal<length){reveal=Math.Min(length,reveal+Math.Max(6,Math.Min(900,(length-reveal)/8)));dirty=true;}
            if(dirty)Invalidate();if(!moving&&reveal>=length)animation.Stop();
        }
        protected override void OnPaint(PaintEventArgs e){base.OnPaint(e);TaskRenderer.Paint(e.Graphics,ClientRectangle,task,reveal,scroll,horizontal,hovering);}
        protected override void OnMouseEnter(EventArgs e){base.OnMouseEnter(e);hovering=true;Invalidate();}
        protected override void OnMouseLeave(EventArgs e){base.OnMouseLeave(e);hovering=false;Invalidate();}
        protected override void OnMouseWheel(MouseEventArgs e){base.OnMouseWheel(e);if((ModifierKeys&Keys.Shift)!=0)horizontal=Math.Max(0,horizontal-e.Delta/120*4);else scroll=Math.Max(0,Math.Min(700,scroll+e.Delta/120*3));Invalidate();}
        protected override void OnMouseDown(MouseEventArgs e)
        {
            base.OnMouseDown(e);if(e.Button!=MouseButtons.Left||e.Y<Height-26)return;
            if(e.X>Width-50)DetailRequested?.Invoke();else if(e.X>Width-100)Clipboard.SetText(task.DisplayContent);else if(e.X>Width-155)ExpandRequested?.Invoke();
        }
        protected override void Dispose(bool disposing){if(disposing){exitDeadline?.Dispose();animation.Dispose();tip.Dispose();}base.Dispose(disposing);}
    }

    internal sealed class Dashboard : Form
    {
        private readonly Label status=new Label(), count=new Label(); private readonly ListBox history=new ListBox();
        private readonly Button minus=new Button(), plus=new Button(), pause=new Button(), quit=new Button();
        private readonly List<Activity> items=new List<Activity>();
        public event Action<int> CapacityChange; public event Action PauseRequested, QuitRequested; public event Action<Activity> DetailRequested;
        public Dashboard()
        {
            Text="Codex Live View";FormBorderStyle=FormBorderStyle.FixedToolWindow;MaximizeBox=false;MinimizeBox=false;ShowInTaskbar=false;TopMost=true;StartPosition=FormStartPosition.Manual;ClientSize=new Size(350,450);BackColor=Palette.Hex(0x101826);ForeColor=Palette.Ink;Font=new Font("Segoe UI",10);
            var title=new Label{Text="◈  CODEX LIVE VIEW",Font=new Font("Segoe UI",13,FontStyle.Bold),ForeColor=Palette.Ink,Bounds=new Rectangle(16,13,320,28)};
            status.Bounds=new Rectangle(16,48,320,44);status.ForeColor=Palette.Muted;
            var limitLabel=new Label{Text="窗口上限",Bounds=new Rectangle(16,99,120,27),ForeColor=Palette.Ink};count.Bounds=new Rectangle(235,98,48,27);count.TextAlign=ContentAlignment.MiddleCenter;count.Font=new Font("Segoe UI",12,FontStyle.Bold);
            Configure(minus,"−",194,96,36);Configure(plus,"+",290,96,36);Configure(pause,"暂停显示",16,410,155);Configure(quit,"退出",180,410,150);
            minus.Click+=(_,__)=>CapacityChange?.Invoke(Math.Max(1,int.Parse(count.Text)-1));plus.Click+=(_,__)=>CapacityChange?.Invoke(Math.Min(6,int.Parse(count.Text)+1));pause.Click+=(_,__)=>PauseRequested?.Invoke();quit.Click+=(_,__)=>QuitRequested?.Invoke();
            var recent=new Label{Text="最近任务",Bounds=new Rectangle(16,136,300,24),Font=new Font("Segoe UI",10,FontStyle.Bold)};
            history.Bounds=new Rectangle(16,164,318,232);history.BackColor=Palette.Hex(0x151E2D);history.ForeColor=Palette.Ink;history.BorderStyle=BorderStyle.None;history.IntegralHeight=false;
            history.DoubleClick+=(_,__)=>{if(history.SelectedIndex>=0&&history.SelectedIndex<items.Count)DetailRequested?.Invoke(items[history.SelectedIndex]);};
            Controls.AddRange(new Control[]{title,status,limitLabel,count,minus,plus,recent,history,pause,quit});
            FormClosing+=(_,e)=>{if(e.CloseReason==CloseReason.UserClosing){e.Cancel=true;Hide();}};
        }
        private void Configure(Button button,string text,int x,int y,int width){button.Text=text;button.Bounds=new Rectangle(x,y,width,28);button.FlatStyle=FlatStyle.Flat;button.FlatAppearance.BorderColor=Palette.Hex(0x27354B);button.BackColor=Palette.Hex(0x192334);button.ForeColor=Palette.Ink;}
        public void Update(Board board,bool healthy,bool paused)
        {
            status.Text=(healthy?"● 本地会话监听中":"● 等待会话目录")+"\n"+board.Slots.Values.Count(s=>s.Task.Active)+" 活动 · "+board.Slots.Count+"/"+board.Limit+" 窗口 · "+board.Pending+" 等待";count.Text=board.Limit.ToString();minus.Enabled=board.Limit>1;plus.Enabled=board.Limit<6;pause.Text=paused?"恢复显示":"暂停显示";
            string[] rows=board.History.Select(a=>a.ShortName+" · "+a.Type+"  "+a.Status+"  "+a.Metrics).ToArray();
            if(!history.Items.Cast<object>().Select(i=>i.ToString()).SequenceEqual(rows)){items.Clear();items.AddRange(board.History);history.BeginUpdate();history.Items.Clear();history.Items.AddRange(rows.Cast<object>().ToArray());history.EndUpdate();}
        }
    }

    internal sealed class WindowsApp : ApplicationContext
    {
        private readonly Board board=new Board();private readonly Dictionary<int,TaskWindow> windows=new Dictionary<int,TaskWindow>();
        private readonly Dashboard dashboard=new Dashboard();private readonly NotifyIcon tray=new NotifyIcon();private readonly Timer tick=new Timer{Interval=250};private readonly SessionMonitor monitor;
        private readonly Control dispatch=new Control();private Batch latest=new Batch();private int? focused;private bool paused, closing;private Rectangle[] lastScreens=new Rectangle[0];
        private const string SettingsKey=@"Software\Free\CodexLiveView";
        public WindowsApp(string home)
        {
            dispatch.CreateControl(); var handle=dispatch.Handle;
            try{using(var key=Registry.CurrentUser.OpenSubKey(SettingsKey))board.SetLimit(Convert.ToInt32(key?.GetValue("WindowLimit",6)??6));}catch(Exception){board.SetLimit(6);}
            tray.Icon=SystemIcons.Information;tray.Text="Codex Live View";tray.Visible=true;
            tray.MouseClick+=(_,__)=>ToggleDashboard();dashboard.CapacityChange+=value=>{board.SetLimit(value);try{using(var key=Registry.CurrentUser.CreateSubKey(SettingsKey))key.SetValue("WindowLimit",board.Limit);}catch(Exception){};board.Receive(latest);Reconcile();};
            dashboard.PauseRequested+=()=>{paused=!paused;Reconcile();};dashboard.QuitRequested+=ExitThread;dashboard.DetailRequested+=ShowDetail;
            monitor=new SessionMonitor(home,batch=>{if(!closing&&dispatch.IsHandleCreated)try{dispatch.BeginInvoke((Action)(()=>{latest=batch;board.Receive(batch);Reconcile();}));}catch(InvalidOperationException){}});
            monitor.Start();tick.Tick+=(_,__)=>{int prior=board.Slots.Count;board.Expire();var screens=Screens();if(prior!=board.Slots.Count||!screens.SequenceEqual(lastScreens)){board.Receive(latest);Reconcile();}};tick.Start();
        }
        private static Rectangle[] Screens()=>Screen.AllScreens.OrderByDescending(s=>s.Primary).Select(s=>s.WorkingArea).ToArray();
        private void ToggleDashboard(){if(dashboard.Visible){dashboard.Hide();return;}var area=Screen.FromPoint(Cursor.Position).WorkingArea;dashboard.Location=new Point(Math.Max(area.Left,Math.Min(area.Right-dashboard.Width,Cursor.Position.X-dashboard.Width/2)),Math.Max(area.Top,area.Bottom-dashboard.Height-6));dashboard.Update(board,monitor.Healthy,paused);dashboard.Show();dashboard.Activate();}
        private void Reconcile()
        {
            if(closing)return;lastScreens=Screens();
            foreach(var id in windows.Keys.Where(id=>paused||!board.Slots.ContainsKey(id)).ToArray())windows[id].Dismiss();
            if(!paused)
            {
                var requests=board.Slots.Values.Select(s=>{var size=PanelLayout.DesiredSize(s.Task,focused==s.Id);var normal=PanelLayout.BaseSize(s.Task);return new LayoutRequest{Id=s.Id,Desired=size,Previous=windows.TryGetValue(s.Id,out var w)?w.Target:Rectangle.Empty,Focused=focused==s.Id,Growing=s.Task.Active&&(size.Width>normal.Width+18||size.Height>normal.Height+18),Completed=!s.Task.Active};}).ToArray();
                var layout=PanelLayout.ArrangeForGrowth(requests,lastScreens,OtherWindows());
                if(layout.Retired.HasValue&&board.Retire(layout.Retired.Value)&&windows.TryGetValue(layout.Retired.Value,out var retired))retired.Dismiss();
                foreach(var slot in board.Slots.Values)
                {
                    if(!layout.Frames.TryGetValue(slot.Id,out var frame))continue;
                    if(!windows.TryGetValue(slot.Id,out var window)||window.IsDisposed)
                    {
                        int id=slot.Id;window=new TaskWindow(slot.Task);windows[id]=window;var instance=window;
                        window.ExpandRequested+=()=>{focused=focused==id?(int?)null:id;Reconcile();};window.DetailRequested+=()=>{if(board.Slots.TryGetValue(id,out var selected))ShowDetail(selected.Task);};
                        window.FormClosed+=(_,__)=>{if(windows.TryGetValue(id,out var existing)&&existing==instance)windows.Remove(id);};
                    }
                    window.Present(slot.Task);window.Place(frame);
                }
            }
            dashboard.Update(board,monitor.Healthy,paused);tray.Text="Codex Live View · "+board.Slots.Count+"/"+board.Limit;
        }
        private Form detail;
        private void ShowDetail(Activity task)
        {
            if(detail!=null&&!detail.IsDisposed)detail.Close();detail=new Form{Text=task.Name+" · 任务详情",ClientSize=new Size(680,480),BackColor=Palette.Hex(0x101826),ForeColor=Palette.Ink,StartPosition=FormStartPosition.CenterScreen};
            var heading=new Label{Text=task.Title+"\n"+task.Path+" · "+task.Status,Dock=DockStyle.Top,Height=60,Padding=new Padding(12),ForeColor=Palette.Ink,Font=new Font("Segoe UI",10)};
            var text=new RichTextBox{Text=task.DisplayContent,ReadOnly=true,Dock=DockStyle.Fill,Font=new Font("Consolas",11),BackColor=Palette.Hex(0x101826),ForeColor=Palette.Ink,BorderStyle=BorderStyle.None,WordWrap=false};detail.Controls.Add(text);detail.Controls.Add(heading);detail.Show();
        }
        private static Rectangle[] OtherWindows()
        {
            var result=new List<Rectangle>();uint pid=(uint)Process.GetCurrentProcess().Id;
            EnumWindows((h,l)=>{GetWindowThreadProcessId(h,out uint owner);if(owner!=pid&&IsWindowVisible(h)&&!IsIconic(h)&&GetWindowRect(h,out RECT r)&&r.Right-r.Left>100&&r.Bottom-r.Top>90)result.Add(Rectangle.FromLTRB(r.Left,r.Top,r.Right,r.Bottom));return result.Count<35;},IntPtr.Zero);return result.ToArray();
        }
        private delegate bool EnumProc(IntPtr h,IntPtr l);
        [StructLayout(LayoutKind.Sequential)]private struct RECT{public int Left,Top,Right,Bottom;}
        [DllImport("user32.dll")]private static extern bool EnumWindows(EnumProc proc,IntPtr l);
        [DllImport("user32.dll")]private static extern bool IsWindowVisible(IntPtr h);
        [DllImport("user32.dll")]private static extern bool IsIconic(IntPtr h);
        [DllImport("user32.dll")]private static extern bool GetWindowRect(IntPtr h,out RECT rect);
        [DllImport("user32.dll")]private static extern uint GetWindowThreadProcessId(IntPtr h,out uint pid);
        protected override void ExitThreadCore(){closing=true;monitor.Dispose();tick.Stop();tray.Visible=false;foreach(var window in windows.Values.ToArray())window.Close();detail?.Close();dashboard.Dispose();dispatch.Dispose();tray.Dispose();base.ExitThreadCore();}
    }
}
