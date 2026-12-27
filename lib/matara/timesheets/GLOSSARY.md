# Timesheets

Keeps when the agent of each *Work Item* worked and when it waited for a *Workbench*, so that it can still be read after the *Work Item* ended. It says when, never why, and keeps nothing of a *Work Item* and its *Work Order* but their ids.

## Language

**Line**:
A stretch of time in a *Timesheet*, open until it ends. It is a *Turn* or a *Workbench Wait*.

**Timesheet**:
The record of one *Work Item*: its *Lines*, in the order they started.

**Turn**:
A *Line* for the time the agent worked, until it stopped or was cut off. A prompt usually starts it, and the agent can start by itself.

**Workbench Wait**:
A *Line* for the time a *Work Item* waited for a *Workbench* for one reason.
