# Known problems

Problems in Execution and LLM Workers that were left open on purpose. Read this before you review or work on this code, so you don't report one again or "fix" one without knowing why it was left. An entry is removed when its problem is closed.

## A tool call can run twice

Matara records a tool call when the agent asks for it and drops the record when it answers. If Matara performed a call and went down before recording its answer, the call is replayed, or a resumed agent decides to call it again. Work refuses most repeats by its own rules, but the tools that create or change something without a rule against a repeat can do it twice: `create_work_item` creates a second child, `ask` sends a second *Ask*, and `add_budget` moves the budget again. A replayed `inbox` returns nothing, because the first call marked its entries read, so the agent never sees them. The user left this open on 2026-12-21; closing it needs a record of what each call did, or tools that are safe to repeat.

## A Turn in flight is lost when Matara cannot rejoin the Harness

When Matara cannot rejoin a running *Harness*, it stops it, starts it again and resumes its session. The *Turn* in flight is interrupted, and the *LLM Worker* is told so.

## Stopping an agent mid-Turn and resuming is tried only with Claude Code

An acceptance run stopped Claude Code during a command and resumed its session: the session was kept, the interrupted command ran a second time, and `return_result` ran once. Stopping an agent mid-*Turn* and resuming has not been tried with another *Harness*.

## An idle Work Item holds its Workbench

A *Workbench* is held from the moment its *Work Item* is placed until the *Work Item* is accepted or cancelled, including while it waits in review, is pushed back, is paused, or waits for its children. This is the simple version, kept on purpose. Every held *Workbench* counts against its offer's capacity, so an offer can fill with waiting parents whose children then cannot be placed; with a capacity of 1, one parent and its child deadlock. It is left open to investigate. The answer is expected to depend on the provider and how it runs its workloads, so releasing an idle *Workbench* is not something to build into Matara alone.

## Spend can be counted twice

If Matara is killed between Work accepting a spend report and Execution recording that it reported it, the same amount is reported again after the replay. Work was left unchanged on purpose. Closing it needs Work to recognise a repeated report, with a key on the report.

## Who owns the inference API

For the Ducktory *Harness*, the Workbench Provider's configuration holds the API address, the models, their prices and context size, and a *Station* only names a model. The user accepted this on 2026-12-21 and expects it to move: tuning it in a *Floor* file can matter, and the provider may not stay in charge of the inference API, its cost and its capabilities. Matara extensions are the likely home. Don't extend the provider's model settings without asking.

## A Work Item that no offer fits waits forever without a flag

It never gives up by itself, which was decided. Execution can say why it waits, but nothing shows that in the UI or the API yet. Closing it means exposing the reason.

## An LLM Worker that ends its Turn early is not prompted again

When an *LLM Worker* ends a *Turn* while its *Work Item* still needs work and nothing new is in its inbox, Matara waits for something to arrive and never prompts it again. Its *Closing Message* is kept and shown to nobody. Closing it takes a decision on when to prompt an *LLM Worker* that has stopped on its own.

## An event of Work a listener cannot handle is skipped after ten tries

LLM Workers hears the events of Work one at a time, so an event that keeps failing would hold up every *LLM Worker*. After ten tries it is set aside and the ones behind it go on. The *LLM Worker* it was about can stay where it was until something else happens in its *Work Order*.

## What happened between two reads of a session is not all kept

Execution keeps where a session stands now, and every text it wrote. When a *Harness* starts to work again by itself before LLM Workers has read how it stopped, the outcome and the error of the earlier *Turn* are gone. Its texts are kept, and its end is taken from the start of the next one. A prompt cannot cause this, because it is refused until its sender has read the last change.

## A session waits when the message about it is lost while Matara runs

LLM Workers reads a session when Execution tells that it changed, and every session when it starts. When the process that saved a change dies before it told, LLM Workers reads that change only with the next one or after a restart. Closing it takes a read on a timer.

## What an LLM Worker wrote is kept twice and never removed

Execution keeps every text of a session so that LLM Workers can read it later, and LLM Workers keeps the same text as an *In-Turn Message* or a *Closing Message*. Nothing removes either, also not when the *Work Item* has ended. Closing it takes a decision on how long Execution keeps the texts LLM Workers has read.

## The token of a gone Worker still works

Every *Worker* of a *Work Item* acts as the same principal, `worker:<work item id>`, so Work cannot tell a call of a *Worker* that is gone from a call of the next one. Execution keeps them apart by stopping the *Harness* before it assigns again. Closing it takes a principal for each assignment.

## The Dispatcher retries and resyncs on a timer

The Dispatcher can be woken by a *Work* event before Work's read model has the *Work Item*, so it retries on a timer and resyncs all running *Work Items* periodically. The cause is the wake-up arriving too early; the timer is a net under it. Closing it means waking the Dispatcher only once the read model has caught up.

## The agent's working directory is fixed

It is `/workspace`, because Matara cannot see into a *Workbench*. Having the provider tell Matara would change a protocol message, and that is not decided.

## Every permission request is allowed and Workbenches are not locked down

An agent's permission requests are all allowed, and the Workbench containers the Docker provider creates have no hardening. Security and hardening are deliberately last.

## A missing Harness is found only when the agent starts

Offers don't list Harnesses, so a *Station* that needs a particular image must require a label that only that offer carries. Otherwise it can be placed on an offer that can't supply its *Harness*, and `agent/start` fails with a *Blocker*. Closing it depends on how Harnesses get installed, which isn't known yet.

## Whether to support a remote agent is not decided

The old run path had a `remote-acp` *Harness*: the runner dialed an agent over a WebSocket instead of starting one. Execution has none. An agent is whatever the provider starts for a *Workbench*, and `agent/start` carries only the *Harness*'s name, so neither a *Station*'s settings nor a *Floor* secret can tell a provider where a remote agent is. The acceptance suite reaches its stand-in agent with a WebSocket client that the provider runs as a *Harness* command inside the *Workbench*. The user left this open on 2026-12-22. Closing it takes a decision on whether `remote-acp` is supported, and if so whether `agent/start` carries the *Station*'s *Harness* settings or Matara dials the agent itself.

## Not carried over from the old run path

The *Transcript*, *Heartbeats*, *Approval Requests* and Skills. The *In-Turn Messages* and *Closing Messages* are kept, and shown nowhere.

## A Setup cut off by a restart or a lost connection starts over

A Setup in flight when Matara restarts or the connection to the *Workbench Provider* drops starts over on a new *Workbench*. The command is not rejoined and its result is lost, so a long setup script runs again from the start.

## One Matara node is assumed

There is one Dispatcher, and some of what it reads, such as which providers are connected and their offers, is local to the node. Running more than one node needs both reworked.

## A provider that never returns keeps its Work Items

When a provider disconnects and never comes back, without being deleted, its *Work Items* stay with it. Nothing moves them to another provider.
