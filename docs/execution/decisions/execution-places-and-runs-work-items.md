# How Execution places and runs a Work Item

- A *Work Item* that no offer fits waits. Execution can say why, and it never gives up by itself.
- A *Work Item* is placed only on a *Workbench Provider* that its *Floor* is granted.
- A *Workbench* that is not reported `ready` or `failed` within five minutes is destroyed and the *Work Item* gets a *Blocker*. So does a *Workbench* that fails, an `agent/start` that fails, and a *Harness* without `mcpCapabilities.acp`.
- The ACP session uses the working directory `/workspace`. It is fixed for now because Matara cannot see into a *Workbench*; having the provider tell Matara would change a message and is not decided.
- All permission requests of a *Harness* are allowed for now.
- Execution assigns `worker:<work item id>` as the *Worker* of the *Work Item* once the *Harness* answered `initialize`, and leaves the id of the *Session* with the assignment. LLM Workers starts, prompts and reads the *Session* by that id.
- A *Harness* that exits is started again in the same *Workbench* and its *Session* is resumed. When the *Session* cannot be resumed it is lost, and Execution starts the *Harness* there again for a new one and assigns a *Worker* again once Work says that the *Work Item* waits. The third stop within ten minutes raises a *Blocker* instead.
- Losing the *Workbench* loses the *Session* too.
- Execution stores the current state of a *Session* and every text it wrote, numbered. It publishes a message when a *Session* changed, and LLM Workers then reads the state and the new texts.
- A prompt names the version of the *Session* its sender read last, and is refused when the *Session* changed since.
- Not carried over from the old run path yet: *Transcripts*, *Heartbeats*, *Approval Requests*, setup scripts, Skills and Extensions.
- Matara keeps what it sent a *Harness* until an `agent/attach` says the provider received it, because the protocol tells it what the provider received only then.
