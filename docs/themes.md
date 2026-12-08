# Signal and Night

`assets/css/themes.css` defines the root tokens. Signal is the light default and Night is the dark palette. The root's `data-theme` selects the palette. The browser switch in `assets/js/theme.js` stores an explicit choice under `phx:theme` and follows `prefers-color-scheme` until then. The fonts are variable WOFF2 files in `priv/static/fonts` with their SIL Open Font Licenses.

Add a theme in a root selector such as `:root[data-theme="name"]`, after the current palettes. Set its `color-scheme` and the same semantic values for text, surfaces, borders, radii, navigation, accents and states. The same Tailwind utilities and Mishka variants read those values for every palette. Set the root's `data-theme` to the new name to use it. The browser switch stays Office / Factory: Office selects the light palette and Factory the dark one.

- Use `Layouts.app` with `flash`, `current_scope` and `section={:orders}` or `section={:floors}` where applicable. It provides the floating navigation and 1180px content shell.
- Use `MataraWeb.Components.Card.card` with `variant="theme-panel"` or `variant="theme-needs-you"`. Use `Table.table variant="theme-table"` with its usual columns or row slots. The generated table wrapper scrolls horizontally.
- Use `Button.button variant="default" color="primary"` and the base Mishka text, email, password and textarea fields. For budget use `MataraWeb.Components.Headless.Meter.meter` with `id`, `value` and `max`. Provide an accessible name via `aria-label` or the meter's visible `label`.
- Use `theme-title`, `theme-heading`, `theme-label`, `theme-fact` and `theme-link` for typography. Use `--hairline`, `--panel-gap`, `--well-*`, `--station-*` and `--map-line` for screen layouts.
- Use `MataraWeb.WorkComponents.state_badge` for a bead with text and `state_bead` for a decorative mark (`shape="dot"` in History). Set `data-work-state` on related text to inherit `--state-color`. Use `work-cancelled` on cancelled titles. Held, paused and pushed back share a color.
