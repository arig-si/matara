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
- [Execution](./lib/matara/execution/GLOSSARY.md): runs *Sessions* with a *Harness*, each on a *Workbench* of its own
- [LLM Workers](./lib/matara/llm_workers/GLOSSARY.md): decides what an *LLM Worker* is told, when, and when it is done
- [Timesheets](./lib/matara/timesheets/GLOSSARY.md): keeps when the agent of each *Work Item* worked and when it waited for a *Workbench*
- [Work](./lib/matara/work/GLOSSARY.md): hands *Work Items* of a *Work Order* to *Workers* and follows them to the end
- [Planning](./lib/matara/planning/GLOSSARY.md): keeps a *Worker*'s plan for its *Work Item*, as *Work Parts*

## Relationships

- **Work → LLM Workers → Execution**: LLM Workers hears from Work that a *Work Item* needs a *Worker*, asks Execution for a *Session* and prompts it, follows what Execution publishes about it, and asks Execution to close it. Work and Execution know neither LLM Workers nor each other
- **LLM Workers → Timesheets**: LLM Workers tells Timesheets when a *Turn* or a wait for a *Workbench* starts and ends
- **Work → Planning**: Planning asks Work who the *Worker* and the *Customer* of a *Work Item* are and which state it is in, and a *Work Item* with a planned or started *Work Part* cannot be returned; when a *Work Item* is cancelled, those *Work Parts* are cancelled

[`.reach.exs`](./.reach.exs) defines the architecture's layers and which may depend on which; `mix matara.arch.check` enforces it.
