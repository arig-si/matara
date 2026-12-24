# Runtime

What is left of how *Work Items* were run before Execution: the *Runs*, *Approval Requests* and *Transcripts* recorded then, which users can still read. No *Runtime Implementation* can connect any more.

## Language

**Approval Request**:
A permission request from the agent a *Runner* drives, for a user to decide. It belongs to one *Run* and offers only actions the agent can carry out.

**Heartbeat**:
A sign of life from a *Runner*, for one *Run*.

**Run**:
One launch of a *Runner* for a *Work Item* by a *Runtime Implementation*, numbered from one, in the state its *Runtime Implementation* and its *Runner* last reported. A crash, missing *Heartbeats* or a cleared *Blocker* leads to the next *Run*.

**Runner**:
The program a *Run* starts to do the work, such as matarunner. It is the *Work Item*'s *Worker*, whichever *Run* it is in.

**Runtime**:
The system through which Matara runs *Work Items*, which *Runtime Implementations* connect to.

**Runtime Implementation**:
A component outside Matara that carries out *Runs* for an installation, across *Floors*, such as Matara Docker.

**Transcript**:
The record of a *Runner*'s *Turns*, kept per *Attempt*.

**Turn**:
One stretch of work by a *Runner*, from a prompt to its agent until it stops to wait or returns the *Work Item*. A *Work Item*'s *Turns* are numbered across its *Runs*.
