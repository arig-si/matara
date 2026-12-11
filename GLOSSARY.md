# Matara

Matara models the configuration and identities used to hand off and carry out Work Orders. Work's language is in [lib/matara/work/GLOSSARY.md](./lib/matara/work/GLOSSARY.md), and the Runtime's in [lib/matara/runtime/GLOSSARY.md](./lib/matara/runtime/GLOSSARY.md).

## Language

- **File** — A stored blob with a SHA-256 digest, size and media type. It belongs to no *Floor* and has no name; bytes are stored once per digest.
- **Floor** — A workspace with a history of Revisions.
- **Floor File** — A *File* a *Floor* holds, which the Floor lists, Work attachments name by digest, and returned bundles are recorded as. A Floor holds one per digest.
- **Profile** — A named *Runner* configuration for one Station. A *Runner* uses the selected Profile of its Station, when present.
- **Revision** — One version of a Floor's *Runtime* configuration and Station topology. The first Work Order using it freezes that configuration.
- **Skill** — A named archive in a *Revision* that a *Station* can load. Its archive is its own *File*, not a *Floor File*.
- **Station** — A supplier identity within one *Revision*, with a *Station Group* and its own job, prompt, ordered *Profiles* and *Skills*.
- **Station Group** — A node in a Revision’s tree that contains Stations and may designate a direct Station as its root.
