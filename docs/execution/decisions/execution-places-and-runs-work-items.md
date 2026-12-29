# How Execution places and runs a Work Item

- A *Work Item* that no offer fits waits. Execution can say why, and it never gives up by itself.
- A *Work Item* is placed only on a *Workbench Provider* that its *Floor* is granted.
- A *Workbench* that is not reported `ready` or `failed` within five minutes is destroyed and the *Work Item* gets a *Blocker*. So does a *Workbench* that fails, an `agent/start` that fails, and a *Harness* without `mcpCapabilities.acp`.
- The ACP session uses the working directory `/workspace`. It is fixed for now because Matara cannot see into a *Workbench*; having the provider tell Matara would change a message and is not decided.
- All permission requests of a *Harness* are allowed for now.
- Execution assigns `worker:<work item id>` as the *Worker* of the *Work Item* once the *Harness* answered `initialize`, and leaves the *Harness*'s id with the assignment. Whoever reaches the *Harness* does it by that id.
- A *Harness* that exits is started again in the same *Workbench* and its session is resumed. When the session cannot be resumed it is lost, and Execution starts another *Harness* there and assigns a *Worker* again once Work says that the *Work Item* waits. The third stop within ten minutes raises a *Blocker* instead.
- Losing the *Workbench* loses the session too.
- Execution keeps where the session of a *Harness* stands and every text it wrote, numbered. It tells that something happened, and LLM Workers reads what is new.
- A prompt names the version of the *Harness* its sender read last, and is refused when something happened since.
- Not carried over from the old run path yet: *Transcripts*, *Heartbeats*, *Approval Requests*, setup scripts, Skills and Extensions.
- Matara keeps what it sent a *Harness* until an `agent/attach` says the provider received it, because the protocol tells it what the provider received only then.
