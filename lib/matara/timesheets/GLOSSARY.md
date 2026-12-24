# Timesheets

Keeps when the agent of each *Work Item* worked and when it waited for a *Workbench*, so that it can still be read after the *Work Item* ended. It says when, never why, and knows a *Work Item* only by its id.

## Language

**Timesheet**:
The record of one *Work Item*: its *Turns* and its *Workbench Waits*.

**Turn**:
The time from a prompt to the agent until the agent stopped or was cut off.

**Workbench Wait**:
The time a *Work Item* waited for a *Workbench* for one reason.
