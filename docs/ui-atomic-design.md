# UI components by atomic design level

The new UI is built from Svelte components under `assets/ducktory/`, organized by level. This is the only place the levels are defined.

The components are the exports of [`assets/ducktory/design-system/index.ts`](../assets/ducktory/design-system/index.ts), where each export's path shows its level.

## Levels

| Level | What it is | Examples |
| --- | --- | --- |
| Tokens | Values, not components: colour, type, radius, shadow. | `tokens.css`, `theme.css` |
| Atoms | One control or mark that cannot be split into smaller components of ours. | Button, Badge, Input, Select, DuckIcon |
| Molecules | A few atoms composed to do one job, used inside a section. | Field, Card, Dialog, Menu, Tabs, Logo |
| Organisms | A section of a page that stands on its own. | Gantt, Table, TopBar, PageHeader |
| Templates | Page layouts that say where sections go, with slots and no data. | Page shell, list page, detail page |
| Views | A real page: a template filled with organisms and real data. | |

## Rules

- **Imports only go downward.** A molecule imports atoms, an organism imports molecules and atoms, and so on. Nothing imports from a level above.
- **Knowledge has a ceiling.** Atoms to templates know nothing about the product's domain (Work Orders, Floors, Stations) and nothing about LiveView. Only views receive the `live` object and domain data.

## Applying it

- Classify by what a component is for the page, not by how it is built or how big it is. Select is an atom even though it is built from several UI SDK parts. Gantt is an organism even though it composes almost nothing.
- A compound component is one unit: Card with its header, title and footer lives in one folder at one level.
- When a component is borderline, decide once; the folder the component sits in records the decision.
- No level exists for its own sake.
- A view says what a thing is; the design system decides how it looks. A view uses no utility classes, and no prop that mirrors one (`nowrap`, `pinned`, `round`).
- When a view needs something the design system lacks, add or extend a component, named for what the thing is. If that is out of scope for the change, use a layout class and report it when you hand over the work. Type, color and surfaces are never set in a view.
- Organisms may use classes to arrange their parts. Surfaces, borders, type and color come from atoms and tokens.
- Space between parts comes from `BlockStack` and `InlineStack`, with a gap from the named scale in the theme.
- A bordered surface is a `Surface` with the role of what it is: `card`, `code`, `table`, `placeholder`, `popup`, `node` or `node-group`.

## Domain-specific components

Sections that only make sense for this product, such as a state badge with its state-to-colour map or a revision picker, stay out of the design system. They live beside the view that uses them under `views/<page>/`, and move to `views/shared/` when a second page needs one.

## Folders

```
assets/ducktory/
  design-system/
    tokens.css
    theme.css
    styles.css
    atoms/<name>/
    molecules/<name>/
    organisms/<name>/
    templates/<name>/
    index.ts          public entry
  views/
    shared/
    <page>/
  playground/
```

A folder appears with its first component.
