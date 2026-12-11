# Work and the Runtime

How a *Work Item* gets a *Runner*, how the *Runner* talks to Matara as the *Work Item*'s *Worker*, and how a *Blocker* stops and restarts its *Runs*. Work recognises the *Worker* by the assignment the Runtime records on every *Run*; [ADR 0002](adr/0002-work-records-its-worker.md) says why. The terms are in the [Work](../lib/matara/work/GLOSSARY.md) and [Runtime](../lib/matara/runtime/GLOSSARY.md) glossaries.

```mermaid
sequenceDiagram
    autonumber
    actor User
    participant Web as Matara web (REST/MCP)
    participant Work as Work context
    participant RT as Runtime context
    participant Docker as Matara Docker
    participant Runner as Runner (matarunner)

    rect rgba(127,119,221,0.12)
    note over User,Runner: Provisioning
    User->>Web: submit Work Order
    Web->>Work: submit
    Work-->>RT: event: Work Item created, Wanted running
    note over RT: wi_x should have Run 1
    Docker->>Web: list the Floor's Runs
    Web->>RT: list Runs
    RT-->>Docker: wi_x: Run 1 wanted
    Docker->>Web: Run 1 is running
    Web->>RT: record Run 1's state
    Docker->>Web: credential for wi_x, Run 1
    Web->>RT: issue credential for principal runner wi_x/1
    RT->>Work: assign runner wi_x/1 as Worker of wi_x
    Work->>Work: event: Worker assigned
    RT-->>Docker: credential
    Docker->>Runner: start with credential, Run 1
    end

    rect rgba(29,158,117,0.12)
    note over User,Runner: The Runner at work
    Runner->>Web: read the Work Item
    Web->>RT: authenticate: principal runner wi_x/1
    Web->>Work: read as runner wi_x/1
    Work->>Work: is runner wi_x/1 the assigned Worker?
    Work-->>Runner: the Work Item, with Wanted
    Runner->>Web: Heartbeat, Session
    Web->>RT: record for Run 1
    Runner->>Web: Ask, return, spend
    Web->>Work: act as runner wi_x/1, the assigned Worker
    Runner->>Web: Approval Request, Transcript part
    Web->>RT: record for Run 1
    Work-->>Runner: wake: Wanted idle (budget)
    note over Runner: no new Turn while Wanted is idle for the budget
    end

    rect rgba(216,90,48,0.12)
    note over User,Runner: A Blocker, and the retry
    Docker->>Web: Run 3 crashed three times in a row
    Web->>RT: record the crashes
    RT->>Work: raise a Blocker as runner wi_x/3
    Work->>Work: event: Blocker raised
    note over RT: no new Run while its Blocker is open
    User->>Web: retry wi_x
    Web->>Work: clear the Blocker
    Work-->>RT: event: Blocker cleared
    note over RT: wi_x should have Run 4
    Docker->>Web: credential for wi_x, Run 4
    Web->>RT: issue credential for principal runner wi_x/4
    RT->>Work: assign runner wi_x/4 as Worker of wi_x
    Docker->>Runner: start with credential, Run 4
    Runner->>Web: late call with Run 3's credential
    Web->>Work: act as runner wi_x/3
    Work-->>Runner: 403: not the Worker of wi_x
    end
```

## Where each part lives

- `Matara.Work` knows Work Orders, Work Items, Asks, Blockers, Wanted and the Worker. It knows nothing of Runs, and its events are in the `work` partition.
- `Matara.Runtime` knows Runs, Heartbeats, reports, runner tokens, Approval Requests and Transcripts. Its events (`runs.*`) are in the `runtime` partition. It records its own History of Approval Requests. It reaches Work only through the `Matara.Work` facade, acting as any Worker would, and listens to Work's events: `RaisedBlockers` raises its Blockers in Work, and `ClearedBlockers` learns when one is cleared.
- `Matara.CrossContext` puts the two together for the screens: each Work Item with its current Run and waiting Approval Requests, the troubled Work Items, the "needs you" counts, a Work Order's History with the Runtime's approval entries merged in, and the retry action.
- `.reach.exs` lets the `runtime` layer use `work`, forbids the other way round, and forbids the Runtime to call `Matara.Work.*.*`.
