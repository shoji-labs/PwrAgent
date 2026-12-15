using System.Management.Automation;
using System.Threading.Tasks;

namespace PwrAgent
{
    // The job behind Start-Thinking in an attached terminal: it is running until the agent answers the
    // message, and the answer is its output. A Job of its own type rather than a thread job, which would
    // hold a runspace open only to wait.
    public sealed class ThinkingJob : Job
    {
        public ThinkingJob(string name, string message, Task<string> answer) : base(message, name)
        {
            PSJobTypeName = "Thinking";
            SetJobState(JobState.Running);
            answer.ContinueWith(Complete, TaskContinuationOptions.OnlyOnRanToCompletion);
        }

        private void Complete(Task<string> answer)
        {
            if (JobStateInfo.State != JobState.Running) { return; }
            Output.Add(PSObject.AsPSObject(answer.Result));
            Output.Complete();
            SetJobState(JobState.Completed);
        }

        public override string StatusMessage { get { return string.Empty; } }

        public override bool HasMoreData { get { return Output.Count > 0; } }

        public override string Location { get { return "claude"; } }

        public override void StopJob()
        {
            if (JobStateInfo.State == JobState.Running) { SetJobState(JobState.Stopped); }
        }
    }
}
