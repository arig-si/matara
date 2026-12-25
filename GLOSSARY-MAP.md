# Glossary Map

## Contexts

- [Access](./lib/matara/access/GLOSSARY.md)
- [Accounts](./lib/matara/accounts/GLOSSARY.md)
- [Files](./lib/matara/files/GLOSSARY.md)
- [Repositories](./lib/matara/repositories/GLOSSARY.md)
- [Extensions](./lib/matara/extensions/GLOSSARY.md)
- [Floors](./lib/matara/floors/GLOSSARY.md)
- [Workbench Providers](./lib/matara/workbench_providers/GLOSSARY.md)
- [Revisions](./lib/matara/revisions/GLOSSARY.md)
- [Execution](./lib/matara/execution/GLOSSARY.md): places *Work Items* on *Workbenches* and drives their agents
- [Timesheets](./lib/matara/timesheets/GLOSSARY.md): keeps when the agent of each *Work Item* worked and when it waited for a *Workbench*
- [Work](./lib/matara/work/GLOSSARY.md): hands *Work Items* of a *Work Order* to *Workers* and follows them to the end
- [Planning](./lib/matara/planning/GLOSSARY.md): keeps a *Worker*'s plan for its *Work Item*, as *Work Parts*
- [Runtime](./lib/matara/runtime/GLOSSARY.md): keeps the *Runs*, *Approval Requests* and *Transcripts* recorded before Execution

## Relationships

- **Execution → Timesheets**: Execution tells Timesheets when a *Turn* or a wait for a *Workbench* starts and ends, and keeps none of it
- **Work → Planning**: Planning asks Work who the *Worker* and the *Customer* of a *Work Item* are and which state it is in, and a *Work Item* with a planned or started *Work Part* cannot be returned
- **Work → Runtime**: the Runtime closes the *Approval Requests* of a *Work Item* that ended

[`.reach.exs`](./.reach.exs) defines the architecture's layers and which may depend on which; `mix matara.arch.check` enforces it.
