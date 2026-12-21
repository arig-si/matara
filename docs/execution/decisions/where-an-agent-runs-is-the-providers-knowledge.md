# Where an agent runs is the provider's knowledge

An agent may be a process inside the *Workbench* or something the provider runs itself. `agent/start` does not say which, and the protocol has no way to read or write files or run commands in a *Workbench*; the provider owns that, and Matara only speaks ACP to the agent.
