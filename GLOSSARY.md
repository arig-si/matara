# Matara

Matara models the configuration and identities used to hand off and carry out Work Orders.

## Language

- **ApprovalRequest** — A harness permission request held by a *Runner* for a person to decide. It belongs to one *Run* of a *Work Item* and offers only actions the harness can carry out.

- **Ask** — A question or a direction addressed to a *Customer* or the supplier of a child *Work Item*. It stays open until answered or until its *Work Item* is accepted or cancelled.
- **Attempt** — One pass at fulfilling a *Work Item*, numbered from one and advanced by rejection.
- **File** — A stored blob with a SHA-256 digest, size and media type. It belongs to no *Floor* and has no name; bytes are stored once per digest.
- **Floor** — A workspace with a history of Revisions.
- **Floor File** — A *File* a *Floor* holds, which the Floor lists, Work attachments name by digest, and returned bundles are recorded as. A Floor holds one per digest.
- **Hold** — A condition on a *Work Item* that suspends launch or replacement until an explicit act clears it.
- **Profile** — A named runner configuration for one Station. A Work Item uses the selected Profile of its supplier Station, when present.
- **Revision** — One version of a Floor's Runtime configuration and Station topology. The first Work Order using it freezes that configuration.
- **Run** — An execution wanted for a *Work Item*, identified by an increasing number local to that item.
- **Runner** — The principal for a Work Item, acting as its supplying Station.
- **Runtime** — The installation-wide principal that reconciles and reports execution state across Floors.
- **Skill** — A named archive in a *Revision* that a *Station* can load. Its archive is its own *File*, not a *Floor File*.
- **Station** — A supplier identity within one *Revision*, with a *Station Group* and its own job, prompt, ordered *Profiles* and *Skills*.
- **Station Group** — A node in a Revision’s tree that contains Stations and may designate a direct Station as its root.
- **Work Item** — A request assigned to a *Station* within a *Work Order*.
- **Work Order** — A tree of *Work Items* pinned to one *Revision*.
