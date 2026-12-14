# Ducktory design system

The design system and views of the new UI: Svelte 5, TypeScript, UI SDK
(`@ui-sdk/svelte`) and Tailwind CSS 4, rendered from Phoenix LiveView through
LiveSvelte. Volt builds it; nothing here uses Node.js. A page loads
either this bundle or the old one, chosen by its root layout, until a single
cutover moves every page here and deletes the old one.

## Organization

Components are organized by atomic design level. Read
[docs/ui-atomic-design.md](../../docs/ui-atomic-design.md) before adding, moving or
importing one.

## Architecture constraints

- Do not use SvelteKit or SvelteKit-specific APIs (`$app/*`, `$lib`, `+page`, load functions).
- Views take data as props and report actions through callback props.
- LiveView cannot pass functions. A component rendered from LiveView is a wrapper that takes the `live` prop and turns the view's callbacks into `live.pushEvent` calls, as `playground/Playground.svelte` does.
- Keep purely visual and interaction state local to components.
- Do not implement backend services, API clients, authentication logic or global domain state management.
- Keep mock data and galleries inside `playground/`.
- Centralize design tokens and theme definitions in `design-system/tokens.css` and `theme.css`.
- Avoid Vite-specific APIs (`import.meta.glob`, `import.meta.env`, `?raw` imports) inside `design-system/` and `views/`.
- Import icons by name from `@lucide/svelte` with a named import. The build replaces the barrel with the icons these files name, so `import * as` and re-exports of it do not work.

## Talking to LiveView

One way for each need. The playground shows them working.

- Navigation is always an anchor: spread `navigate(href)` or `patch(href)` from `views/shared/links.ts` onto it. The LiveView sends the `href` of each row.
- A view is rendered through a `<View>Page.svelte` wrapper beside it, registered in `components.js`.
- State in the URL: the LiveView reads it in `handle_params` and passes it as a prop.
- Dialogs that change something: the LiveView holds which dialog is open and its error; the fields stay in the view. Use `FormDialog`, and `reply` from `views/shared/reply.ts` so the button waits for the server.
- Forms: the LiveView passes `MataraWeb.FormProps.build(form, fields)`, never the form itself, and the view uses `createForm` from `views/shared/form.svelte.ts`. A field's value is sent back only when `echo` names it.
- HTTP requests that need the session and CSRF token (log out): `views/shared/HttpForm.svelte`. Its fields are disabled until the CSRF token loads; it then focuses the one marked `autofocus`. Set `submitNow` when the LiveView has to approve the values first.
- Flash, the lost-connection notice and the top bar: `MataraWeb.Layouts.shell`. A view never renders them.
- Times: pass `MataraWeb.Moment.props(at, now)` and show it with `Timestamp`. Money: pass `Matara.Money.format/1`.
- A list that reorders while the user is on it: `keepFocus` from `views/shared/keepFocus.svelte.ts`.

Components are rendered on the server in QuickBEAM, which has no `Intl`.

## UI SDK

Read `../node_modules/@ui-sdk/svelte/docs/llms.txt`, then only the component pages
you need, such as `docs/components/select.md`. To build a new component, also
search `docs/core.md` by heading, and read `rendering.md` next to it.

## Entry points

- `components.js`: the components LiveView can render, by name. A new one is added here. The development build uses `playground/components.js`, which adds the playground to it.
- `app.js`, `server.js`, `app.css`: the browser, server rendering and Tailwind entries.
- `playground/`: mock data and galleries, served at `/dev/playground` in development builds only.
- `design-system/index.ts`: the public entry. Import components from here.
- `../package.json`: the npm packages.

## Design rules

- Components read semantic tokens (`bg-primary`, `text-muted-foreground`,
  `border-input`), never raw `--dt-*` values or hex codes.
- Token names follow shadcn/ui, so registry components drop in. shadcn's
  `accent` is a subtle hover fill. Duck Orange is `brand` (`bg-brand`, `text-brand-foreground`).
- Text that is less important or needs the user takes a `tone` (`secondary`, `attention`) from `design-system/tones.ts`, the one source of those colors. A `Link` inside a secondary tone drops its emphasis by itself.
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

- `mix matara.assets.install_npm`: installs the packages in `package.json` from `npm.lock`.
- `mix matara.volt.build`: builds the browser and server rendering bundles.
- Volt compiles with, and bundles, its own pinned Svelte. Keep `svelte` in `package.json` at that version (`Volt.Plugin.Svelte.runtime_packages()`).
- To change packages, edit `package.json` and run `mix run --no-start -e 'Application.ensure_all_started(:req); File.cd!("assets", fn -> NPM.install() end)'`.

Nothing checks the TypeScript types: the build strips them.
