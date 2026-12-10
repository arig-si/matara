# Runtime

Matara's model of how *Work Items* are run: it decides which *Run* each *Work Item* should have, keeps what is reported about each *Run*, assigns its *Runner* as the *Worker*, and raises a *Blocker* when *Runs* keep failing. *Runtime Implementations*, such as Matara Docker, and their *Runners* carry the *Runs* out.

## Language

**Approval Request**:
A permission request from the agent a *Runner* drives, for a user to decide. It belongs to one *Run* and offers only actions the agent can carry out.

**Heartbeat**:
A sign of life from a *Runner*, for one *Run*.

**Run**:
One launch of a *Runner* for a *Work Item* by a *Runtime Implementation*, numbered from one, in the state its *Runtime Implementation* and its *Runner* last reported. A crash, missing *Heartbeats* or a cleared *Blocker* leads to the next *Run*.

**Runner**:
The program a *Run* starts to do the work, such as matarunner. It is the *Work Item*'s *Worker* while its *Run* is the current one.

**Runtime**:
The system through which Matara runs *Work Items*, which *Runtime Implementations* connect to.

**Runtime Implementation**:
A component outside Matara that carries out *Runs* for an installation, across *Floors*, such as Matara Docker.

**Transcript**:
The record of a *Runner*'s *Turns*, kept per *Attempt*.

**Turn**:
One stretch of work by a *Runner*, from a prompt to its agent until it stops to wait or returns the *Work Item*. A *Work Item*'s *Turns* are numbered across its *Runs*.
