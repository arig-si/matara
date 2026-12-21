# Revisions

Matara's model of what a *Floor*'s *Stations* are and how work flows between them.

## Language

**Extension Reference**:
A *Station*'s declaration of an *Extension*, by its identifier.

**Fork**:
Copying a *Revision* into the *Floor*'s next editable *Revision*.

**Frozen Revision**:
A *Revision* a *Work Order* is pinned to. It can no longer change.

**Revision**:
A numbered version of a *Floor*'s configuration: its *Station Groups*, *Stations* and *Skills*.

**Root Station**:
The *Station* that takes a *Station Group*'s *Work Items*. The top *Root Station* takes each *Work Order*.

**Secret Reference**:
An MCP server header of a *Station* that names a *Floor Secret*.

**Setup Script**:
The shell script a *Runner* runs once per launch.

**Skill**:
A named bundle of instructions held by a *Revision*, which its *Stations* load.

**Station**:
A role in a *Revision* that does *Work Items*, with its prompt, *Skills*, MCP servers, *Extensions* and *Setup Script*.

**Station Group**:
A node in a *Revision*'s tree that contains *Stations* and has one *Root Station*.
