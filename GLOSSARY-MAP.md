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
- [Work](./lib/matara/work/GLOSSARY.md): hands *Work Items* of a *Work Order* to *Workers* and follows them to the end
- [Execution](./lib/matara/execution/GLOSSARY.md): places *Work Items* on *Workbench Offers* and drives their agents
- [Runtime](./lib/matara/runtime/GLOSSARY.md): keeps track of the *Runs* that complete *Work Items*: which *Run* is current, and what is reported about each

## Relationships

- **Work → Runtime**: the Runtime reads each *Work Item*'s state from Work and derives from it the desired state of its *Run*
- **Runtime → Work**: the Runtime assigns a *Runner* as the *Worker* of its *Work Item* and acts through Work as that *Worker*, raising and clearing *Blockers*
- **Execution → Work**: Execution acts through Work as the *Worker* of its *Work Item*, an *LLM Worker*
- **Execution → Workbench Providers**: Execution asks a *Workbench Provider* for *Workbenches* on its *Workbench Offers*

[`.reach.exs`](./.reach.exs) defines the architecture's layers and which may depend on which; `mix matara.arch.check` enforces it.
