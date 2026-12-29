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
- [Execution](./lib/matara/execution/GLOSSARY.md): gets a *Workbench* for each *Work Item* that waits for a *Worker*, runs a *Harness* in it and assigns the *Worker*
- [Timesheets](./lib/matara/timesheets/GLOSSARY.md): keeps when the *Worker* of each *Work Item* worked and when it waited for a *Workbench*
- [LLM Workers](./lib/matara/llm_workers/GLOSSARY.md): decides what an *LLM Worker* is told and when, and keeps what it wrote
- [Work](./lib/matara/work/GLOSSARY.md): hands *Work Items* of a *Work Order* to *Workers* and follows them to the end
- [Planning](./lib/matara/planning/GLOSSARY.md): keeps a *Worker*'s plan for its *Work Item*, as *Work Parts*

## Relationships

- **Work → Execution**: Execution hears from Work which *Work Items* wait for a *Worker*, assigns one once its *Harness* is ready, and gives the *Workbench* back when the *Work Item* ends
- **Work → LLM Workers**: LLM Workers hears from Work that a *Worker* was assigned, and tells Work when it started working and when it is gone
- **Execution → LLM Workers**: LLM Workers starts and prompts sessions through Execution, reaching a *Harness* by the reference Execution left with the assignment, and reads from Execution what happened in them
- **Execution → Timesheets**: Execution tells Timesheets when a wait for a *Workbench* starts and ends, and keeps none of it
- **LLM Workers → Timesheets**: LLM Workers tells Timesheets when a *Turn* starts and ends
- **Work → Planning**: Planning asks Work who the *Worker* and the *Customer* of a *Work Item* are and which state it is in, and a *Work Item* with a planned or started *Work Part* cannot be returned; when a *Work Item* is cancelled, those *Work Parts* are cancelled

[`.reach.exs`](./.reach.exs) defines the architecture's layers and which may depend on which; `mix matara.arch.check` enforces it.
