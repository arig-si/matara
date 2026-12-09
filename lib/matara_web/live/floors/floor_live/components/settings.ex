defmodule MataraWeb.Floors.FloorLive.Components.Settings do
  @moduledoc false
  use Phoenix.Component

  import MataraWeb.Components.MishkaBadge, only: [mishka_badge: 1]
  import MataraWeb.Components.MishkaTypography, only: [mishka_p: 1]

  alias MataraWeb.Components.Molecules.Fact
  alias MataraWeb.Floors.FloorLive.Components.Panel

  attr :data, :map, required: true

  def settings(assigns) do
    ~H"""
    <Panel.panel id="floor-settings" title={"Revision #{@data.number} settings"}>
      <Fact.facts orientation="responsive">
        <Fact.fact
          id="floor-revision-state"
          label="State"
          value={if @data.frozen?, do: "Frozen", else: "Editable"}
          note={if @data.frozen?, do: "A Work Order uses it, so it cannot change."}
        />
        <Fact.fact
          id="floor-handoff-rounds"
          label="Handoff rounds"
          value={to_string(@data.handoff_rounds)}
        />
      </Fact.facts>
      <section aria-labelledby="floor-runtime-label" class="space-y-1">
        <.mishka_p
          id="floor-runtime-label"
          size="text-[12.5px]"
          font_weight="font-semibold"
          class="text-(--muted)"
        >
          Runtime
        </.mishka_p>
        <.mishka_p :if={@data.runtime == []} id="floor-runtime-none" class="text-(--muted)">
          No runtime settings.
        </.mishka_p>
        <dl
          :if={@data.runtime != []}
          id="floor-runtime"
          class="grid grid-cols-[max-content_minmax(0,1fr)] gap-x-4 gap-y-1"
        >
          <%= for {key, value} <- @data.runtime do %>
            <dt class="font-semibold">{key}</dt>
            <dd>{value}</dd>
          <% end %>
        </dl>
      </section>
      <section aria-labelledby="floor-load-on-start-label" class="space-y-1">
        <.mishka_p
          id="floor-load-on-start-label"
          size="text-[12.5px]"
          font_weight="font-semibold"
          class="text-(--muted)"
        >
          Load on start
        </.mishka_p>
        <.mishka_p
          :if={@data.load_on_start == []}
          id="floor-load-on-start-none"
          class="text-(--muted)"
        >
          Nothing is loaded on start.
        </.mishka_p>
        <div :if={@data.load_on_start != []} id="floor-load-on-start" class="flex flex-wrap gap-1.5">
          <.mishka_badge :for={name <- @data.load_on_start} color="natural" variant="outline">
            {name}
          </.mishka_badge>
        </div>
      </section>
    </Panel.panel>
    """
  end
end
