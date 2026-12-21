# Known problems

Problems in Execution that were left open on purpose. Read this before you review or work on this code, so you don't report one again or "fix" one without knowing why it was left. An entry is removed when its problem is closed.

## An agent's conversation is lost when Matara or its worker restarts

Matara keeps nothing of the ACP session. After a restart of Matara, or a crash of the process that works one *Work Item*, it can only begin a new session with the agent. This was left open until the *Trajectory*, the record of an agent's work, exists; it is not designed yet. Resuming would be built on it.

## A Work Item that no offer fits waits forever without a flag

It never gives up by itself, which was decided. Execution can say why it waits, but nothing shows that in the UI or the API yet. Closing it means exposing the reason.

## An agent that ends its Turn early is not prompted again

When an agent ends a *Turn* while its *Work Item* still needs work and nothing new is in its inbox, Matara waits for something to arrive and never prompts it again. Nothing in Execution decides that such a *Work Item* needs a nudge. Closing it takes a decision on when to prompt an agent that has stopped on its own.

## Matara's sent messages pile up until the next attach

Matara keeps every message it sent an agent until the next `agent/attach`, because that is the only point where the protocol tells it what the provider received. On a connection that never drops, this grows for the whole run. Closing it needs the protocol to acknowledge messages outside `agent/attach`.

## The Dispatcher retries and sweeps on a timer

The Dispatcher can be woken by a *Work* event before Work's read model has the *Work Item*, so it retries on a timer and sweeps all running *Work Items* periodically. The cause is the wake-up arriving too early; the timer is a net under it. Closing it means waking the Dispatcher only once the read model has caught up.

## The Worker is recorded with the old runner principal

Work records the *Worker* of a *Work Item* as `runner:<work item id>`. It gets its own identity when the old run path is deleted.

## The agent's working directory is fixed

It is `/workspace`, because Matara cannot see into a *Workbench*. Having the provider tell Matara would change a protocol message, and that is not decided.

## Every permission request is allowed and Workbenches are not locked down

An agent's permission requests are all allowed, and the Workbench containers the Docker provider creates have no hardening. Security and hardening are deliberately last.

## A missing Harness is found only when the agent starts

Offers don't list Harnesses, so a *Station* that needs a particular image must require a label that only that offer carries. Otherwise it can be placed on an offer that can't supply its *Harness*, and `agent/start` fails with a *Blocker*. Closing it depends on how Harnesses get installed, which isn't known yet.

## The old run path is still present

A *Station* still has Profiles beside `worker`, and the Runtime with the old run path is still present but unused. A Runtime connected to the same Matara would also start Runs for the same *Work Items*. Both go when the old path is deleted.

## Not carried over from the old run path

The *Transcript*, *Heartbeats*, *Approval Requests*, setup scripts, Skills and Extensions. A *Work Item* run by Execution shows no *Transcript*.

## One Matara node is assumed

There is one Dispatcher, and some of what it reads, such as which providers are connected and their offers, is local to the node. Running more than one node needs both reworked.

## A provider that never returns keeps its Work Items

When a provider disconnects and never comes back, its *Work Items* stay with it. Nothing moves them to another provider.
