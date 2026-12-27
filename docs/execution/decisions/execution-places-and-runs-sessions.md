# How Execution places and runs a Session

- A *Session* that no offer fits waits. Execution can say why, and it never gives up by itself.
- A *Session* is placed only on a *Workbench Provider* that its *Floor* is granted.
- A *Workbench* that is not reported `ready` or `failed` within five minutes is destroyed and the *Session* is closed with a failure, which LLM Workers raises as a *Blocker*. The same goes for a *Workbench* that fails, an `agent/start` that fails, and a *Harness* without `mcpCapabilities.acp`.
- The agent's ACP session uses the working directory `/workspace`. It is fixed for now because Matara cannot see into a *Workbench*; having the provider tell Matara would change a message and is not decided.
- All of an agent's permission requests are allowed for now.
- LLM Workers assigns `worker:<work item id>` as the *Worker* of the *Work Item*, and its *Session* acts as that principal. A principal has one open *Session* at a time.
- A *Session* takes a prompt only from a caller that has heard everything the *Session* published.
- Not carried over from the old run path yet: *Transcripts*, *Heartbeats*, *Approval Requests*, setup scripts, Skills and Extensions.
- Matara keeps what it sent an agent until an `agent/attach` says the provider received it, because the protocol tells it what the provider received only then.
