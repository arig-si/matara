# How Execution places and runs a Work Item

- A *Work Item* that no offer fits waits. Execution can say why, and it never gives up by itself.
- A *Work Item* is placed only on a *Workbench Provider* that its *Floor* is granted.
- A *Workbench* that is not reported `ready` or `failed` within five minutes is destroyed and the *Work Item* gets a *Blocker*. So does a *Workbench* that fails, an `agent/start` that fails, and a *Harness* without `mcpCapabilities.acp`.
- The agent's ACP session uses the working directory `/workspace`. It is fixed for now because Matara cannot see into a *Workbench*; having the provider tell Matara would change a message and is not decided.
- All of an agent's permission requests are allowed for now.
- Work records the *Worker* with the old runner principal, `runner:<work item id>`, for now.
- Not carried over from the old run path yet: *Transcripts*, *Heartbeats*, *Approval Requests*, setup scripts, Skills and Extensions.
- Matara keeps what it sent an agent until an `agent/attach` says the provider received it, because the protocol tells it what the provider received only then.
