# UI components by atomic design level

The new UI is built from Svelte components under `assets/ducktory/`, organized by level. This is the only place the levels are defined.

## Levels

| Level | What it is | Examples |
| --- | --- | --- |
| Tokens | Values, not components: colour, type, radius, shadow. | `tokens.css`, `theme.css` |
| Atoms | One control or mark that cannot be split into smaller components of ours. | Button, Badge, Input, Select, DuckIcon |
| Molecules | A few atoms composed to do one job, used inside a section. | Field, Card, Dialog, Menu, Tabs, Logo |
| Organisms | A section of a page that stands on its own. | Gantt; later Table, TopBar, PageHeader |
| Templates | Page layouts that say where sections go, with slots and no data. | Page shell, list page, detail page |
| Views | A real page: a template filled with organisms and real data. | |

## Rules

- **Imports only go downward.** A molecule imports atoms, an organism imports molecules and atoms, and so on. Nothing imports from a level above.
- **Knowledge has a ceiling.** Atoms to templates know nothing about the product's domain (Work Orders, Floors, Stations) and nothing about LiveView. Only views receive the `live` object and domain data.

## Applying it

- Classify by what a component is for the page, not by how it is built or how big it is. Select is an atom even though it is built from several UI SDK parts. Gantt is an organism even though it composes almost nothing.
- A compound component is one unit: Card with its header, title and footer lives in one folder at one level.
- When a component is borderline, decide once and record it in the table below.
- No level exists for its own sake.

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

## Components

| Component | Level |
| --- | --- |
| Badge | atom |
| Button | atom |
| Checkbox | atom |
| DuckIcon | atom |
| DuckLoader | atom |
| Input | atom |
| Radio | atom |
| Select | atom |
| Separator | atom |
| Switch | atom |
| Textarea | atom |
| Tooltip | atom |
| Wordmark | atom |
| AppIcon | molecule |
| Card | molecule |
| Dialog | molecule |
| Field | molecule |
| Logo | molecule |
| Menu | molecule |
| Tabs | molecule |
| Gantt | organism |
