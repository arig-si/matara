# LiveViews

A page of the new UI is a Svelte view under `assets/ducktory/views/`, and its LiveView is the data and event shell: it loads the data, passes it as props and handles the events. `playground_live.ex` is an example. The HEEx LiveViews that the router does not name belong to the old UI.

How the Svelte components are organized: [docs/ui-atomic-design.md](../../../docs/ui-atomic-design.md).
