using System;
using System.Collections.Generic;
using System.Drawing;
using System.IO;
using System.Linq;
using System.Web.Script.Serialization;
using System.Threading;
using System.Windows.Forms;

namespace CodexLiveView
{
    internal static class SelfTests
    {
        private static void Require(bool test,string message){if(!test)throw new InvalidOperationException(message);}
        public static void Run()
        {
            var json=new JavaScriptSerializer();var now=DateTimeOffset.UtcNow;
            using(var monitor=new SessionMonitor(Path.GetTempPath(),_=>{}))
            {
                string E(string type,object payload)=>json.Serialize(new {timestamp=now.ToString("o"),type,payload});
                monitor.Ingest("session",E("event_msg",new{type="task_started",turn_id="turn",root_turn_id="turn"}));
                monitor.Ingest("session",E("response_item",new{type="function_call",name="exec_command",call_id="c",arguments=json.Serialize(new{cmd="echo PASSWORD=fixture-secret-74"})}));
                var first=monitor.Snapshot();Require(first.Active.Count==1,"terminal task starts");Require(!first.Active[0].Body.Contains("fixture-secret-74"),"secret masked before display");
                monitor.Ingest("session",E("response_item",new{type="function_call_output",call_id="c",output="Process running with session ID 123\nPASSWORD=fixture-secret-74"}));
                Require(monitor.Snapshot().Active[0].Phase==TaskPhase.Waiting,"continuation waiting phase");
                monitor.Ingest("session",E("response_item",new{type="function_call",name="write_stdin",call_id="p",arguments=json.Serialize(new{session_id=123,chars=""})}));
                Require(monitor.Snapshot().Active[0].Phase==TaskPhase.Running,"resume phase");
                monitor.Ingest("session",E("response_item",new{type="function_call_output",call_id="p",output="Process exited with code 0"}));
                var done=monitor.Snapshot();Require(done.Active.Count==0&&done.Completed.Count==1,"terminal completion");
                Require(!done.Completed[0].Output.Contains("fixture-secret-74"),"output masked");
                monitor.Ingest("session",E("response_item",new{type="custom_tool_call",name="apply_patch",call_id="edit",input="*** Begin Patch\n*** Add File: App.cs\n+class App {}\n*** End Patch"}));
                Require(monitor.Snapshot().Active.Any(a=>a.IsFile&&a.Title=="App.cs"),"patch produces code activity");
                monitor.Ingest("session",E("response_item",new{type="function_call",name="exec_command",call_id="ps",arguments=json.Serialize(new{cmd="@'\nclass Sample {}\n'@ | Set-Content -LiteralPath Sample.cs"})}));
                Require(monitor.Snapshot().Active.Any(a=>a.IsFile&&a.Title=="Sample.cs"),"PowerShell here-string produces code activity");
                monitor.Ingest("session",E("event_msg",new{type="task_complete",turn_id="turn"}));Require(monitor.Snapshot().EndedRoots.Contains("turn"),"root ends");
            }
            var board=new Board();var a=new Activity{Id="a",Root="turn",Body="echo a",Began=now};var b=new Activity{Id="b",Root="turn",IsFile=true,Body="let value = 2",Began=now};
            board.Receive(new Batch{Active=new List<Activity>{a}});int slot=board.Slots.Keys.First();a=a.Copy();a.Phase=TaskPhase.Completed;a.Finished=now;
            board.Receive(new Batch{Completed=new List<Activity>{a}});Require(board.Slots[slot].Task.Id=="a"&&board.Slots[slot].CloseAt==null,"completed task retained");
            board.Receive(new Batch{Active=new List<Activity>{b}});Require(board.Slots[slot].Task.Id=="b","slot reused");
            Require(!board.Retire(slot),"running slot cannot retire");
            var screens=new[]{new Rectangle(0,0,1344,760),new Rectangle(1344,0,1280,760)};
            var requests=Enumerable.Range(0,6).Select(i=>new LayoutRequest{Id=i,Desired=new Size(1320,800),Growing=i==0}).ToArray();var result=PanelLayout.Arrange(requests,screens,new Rectangle[0]);
            Require(result.Count==6,"all windows represented");foreach(var frame in result.Values){var screen=screens.First(s=>s.Contains(frame));Require(frame.Width<=Math.Min(680,screen.Width*.48)&&frame.Height<=Math.Min(420,screen.Height*.48),"hard geometry caps");}
            foreach(var frame in result)Require(!result.Any(other=>other.Key!=frame.Key&&other.Value.IntersectsWith(frame.Value)),"no panel overlap");
            var mask=new SecretRedactor();string sample="API_KEY=fixture-key-75\n-----BEGIN OPENSSH PRIVATE KEY-----\nfixture-private-81\n-----END OPENSSH PRIVATE KEY-----";mask.Learn(sample);
            Require(!mask.MaskText(sample).Contains("fixture-private-81")&&!mask.MaskText("fixture-key-75").Contains("fixture-key-75"),"private key and repeated value masked");
            // Exercise the actual WinForms window creation and animation path, not just the renderer.
            using (var window = new TaskWindow(new Activity { Id="smoke", Name="Test", Body="echo ready" }))
            {
                Rectangle area=Screen.PrimaryScreen.WorkingArea;var frame=new Rectangle(area.Left+12,area.Top+12,Math.Min(330,area.Width/3),Math.Min(165,area.Height/3));
                window.Place(frame);
                var deadline=DateTime.UtcNow.AddSeconds(2);
                do { Application.DoEvents(); Thread.Sleep(12); } while(DateTime.UtcNow<deadline&&window.Bounds!=frame);
                Require(window.IsHandleCreated&&window.Visible&&window.Bounds==frame,"native overlay opens and reaches its layout");
                window.Dismiss();deadline=DateTime.UtcNow.AddSeconds(2);
                do { Application.DoEvents(); Thread.Sleep(12); } while(DateTime.UtcNow<deadline&&!window.IsDisposed&&window.Visible);
                if(!window.IsDisposed&&window.Visible)throw new InvalidOperationException("native overlay exits (bounds="+window.Bounds+", exiting="+window.Exiting+")");
            }
        }
    }
}
