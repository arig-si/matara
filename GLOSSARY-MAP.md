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
- [LLM Workers](./lib/matara/llm_workers/GLOSSARY.md): decides which prompts an *LLM Worker* gets and when, and stores its *Turns* and messages
- [Work](./lib/matara/work/GLOSSARY.md): hands *Work Items* of a *Work Order* to *Workers* and follows them to the end
- [Planning](./lib/matara/planning/GLOSSARY.md): keeps a *Worker*'s plan for its *Work Item*, as *Work Parts*

## Relationships

- **Work → Execution**: Execution reads from Work which *Work Items* wait for a *Worker*, assigns one once its *Harness* is ready, and destroys the *Workbench* when the *Work Item* ends
- **Work → LLM Workers**: LLM Workers handles the event that a *Worker* was assigned, and reports to Work when that *Worker* started and when it is gone
- **Execution → LLM Workers**: LLM Workers starts, prompts and reads a *Session* through Execution, by the reference Execution left with the assignment
- **Execution → Timesheets**: Execution reports to Timesheets when a wait for a *Workbench* starts and ends, and does not store it
- **LLM Workers → Timesheets**: LLM Workers reports to Timesheets when a *Turn* starts and ends
- **Work → Planning**: Planning asks Work who the *Worker* and the *Customer* of a *Work Item* are and which state it is in, and a *Work Item* with a planned or started *Work Part* cannot be returned; when a *Work Item* is cancelled, those *Work Parts* are cancelled

[`.reach.exs`](./.reach.exs) defines the architecture's layers and which may depend on which; `mix matara.arch.check` enforces it.
