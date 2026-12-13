# Ducktory design system

The design system and views of the new UI: Svelte 5, TypeScript, UI SDK
(`@ui-sdk/svelte`) and Tailwind CSS 4, rendered from Phoenix LiveView through
LiveSvelte. Volt builds it; nothing here uses Node.js. Pages move to it one at a
time, and a page loads either this bundle or the old one, chosen by its root layout.

## Architecture constraints

- Do not use SvelteKit or SvelteKit-specific APIs (`$app/*`, `$lib`, `+page`, load functions).
- Keep reusable components independent of application infrastructure.
- Application views receive domain data through props and communicate business actions through callback props.
- LiveView cannot pass functions. A component rendered from LiveView is a wrapper that takes the `live` prop and turns the view's callbacks into `live.pushEvent` calls, as `playground/Playground.svelte` does.
- Keep purely visual and interaction state local to components.
- Do not implement backend services, API clients, authentication logic or global domain state management.
- Keep mock data and galleries inside `playground/`.
- Centralize design tokens and theme definitions in `design-system/tokens.css` and `theme.css`.
- Avoid Vite-specific APIs (`import.meta.glob`, `import.meta.env`, `?raw` imports) inside `design-system/` and `views/`.
- Import icons by name from `@lucide/svelte` with a named import. The build replaces the barrel with the icons these files name, so `import * as` and re-exports of it do not work.

## UI SDK

Read `../node_modules/@ui-sdk/svelte/docs/llms.txt`, then only the component pages
you need, such as `docs/components/select.md`. To build a new component, also
search `docs/core.md` by heading, and read `rendering.md` next to it.

## Layout

```
assets/
  package.json       npm packages, installed by `mix matara.npm.ci`
  ducktory/
    design-system/   portable, production-ready
      tokens.css     raw brand values (--dt-*)
      theme.css      semantic tokens (shadcn names) + Tailwind @theme mapping
      styles.css     the one global stylesheet: layer.css, Tailwind, font, tokens, theme
      atoms/         one folder per component, each with an index.ts
      molecules/
      organisms/
      templates/     created with the first template
      index.ts       public entry: import everything from here
    views/           portable application views (props in, callbacks out)
    playground/      mock data and galleries, in development builds only
    components.js    the components LiveView can render, by name
    app.js           browser entry
    server.js        server rendering entry
    app.css          Tailwind entry
```

## Levels

- **Tokens**: values, not components.
- **Atoms**: one control or mark that cannot be split into smaller components of ours.
- **Molecules**: a few atoms composed to do one job, used inside a section.
- **Organisms**: a section of a page that stands on its own.
- **Templates**: page layouts with slots and no data.
- **Views**: a real page, a template filled with organisms and real data.

Imports only go downward; nothing imports from a level above. Atoms to templates
know nothing about the product's domain (Work Orders, Floors, Stations) or about
LiveView. Only views receive `live` and domain data. Domain-specific components
live beside their view under `views/<page>/`, or `views/shared/` when a second
page needs one.

Classify by what a component is for the page, not by how it is built or how big it
is. A compound component (`Card` and its parts) is one unit in one folder.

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

A new component rendered from LiveView is added to `components.js`. The
development build uses `playground/components.js`, which adds the playground to it.

## Design rules

- Components read semantic tokens (`bg-primary`, `text-muted-foreground`,
  `border-input`), never raw `--dt-*` values or hex codes.
- Token names follow shadcn/ui, so registry components drop in. shadcn's
  `accent` is a subtle hover fill. Duck Orange is `brand` (`bg-brand`, `text-brand-foreground`).
- Text on Duck Orange is always Ink. Orange is never used for text on light
  backgrounds; use `text-brand-strong` when text must read as orange.
- Focus rings are Ink (`--ring`). Orange fails 3:1 on paper.
- Contrast: 4.5:1 for text, 3:1 for control edges, focus rings and state fills.
- Wrap UI SDK parts in `design-system/<level>/<name>/`, typed with
  `ComponentProps<typeof Base>`. Use `Without<T, K>` from `utils.ts` instead
  of `Omit`, which drops known keys from types with an index signature.
- Forward bindable state (`value`, `checked`, `open`) with `$bindable()` and `bind:`.
- Anything that should look like a button but isn't a `Button` (a trigger, a
  link) uses `buttonVariants({ variant, size })`.
- The brand cut: one diagonal, 54° from horizontal, used for the beak's
  left edge and the orange leg of the K. Use it sparingly as an accent.
- Light mode only for now.

## Commands

- `mix phx.server`: rebuilds on change. The playground is at `/dev/playground`. Reload the page to see a change.
- `mix matara.npm.ci`: installs the packages in `package.json` from `npm.lock`.
- `mix matara.volt.build`: builds the browser and server rendering bundles.
- Volt compiles with, and bundles, its own pinned Svelte. Keep `svelte` in `package.json` at that version (`Volt.Plugin.Svelte.runtime_packages()`).
- To change packages, edit `package.json` and run `mix run --no-start -e 'Application.ensure_all_started(:req); File.cd!("assets", fn -> NPM.install() end)'`.

Nothing checks the TypeScript types: the build strips them.
