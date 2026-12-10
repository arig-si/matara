defmodule MataraWeb.Floors.FloorLive.Components.StationDetailsDrawer do
  @moduledoc false
  use Phoenix.Component

  import MataraWeb.Components.MishkaBadge, only: [mishka_badge: 1]
  import MataraWeb.Components.MishkaDrawer, only: [mishka_drawer: 1]
  import MataraWeb.Components.MishkaTypography, only: [mishka_h3: 1, mishka_h4: 1, mishka_p: 1]

  alias Phoenix.LiveView.JS

  @id "floor-station-drawer"
  @unless_on_a_tile "body:not(:has([data-station-tile]:is(:hover, :focus-visible))) ##{@id}"

  def keep_open(js \\ %JS{}), do: JS.exec(js, "data-pb-open", to: "##{@id}")

  attr :station, :map, required: true
  attr :close_href, :string, required: true

  def station_details_drawer(assigns) do
    assigns = assign(assigns, id: @id, unless_on_a_tile: @unless_on_a_tile)

    ~H"""
    <.mishka_drawer
      id={@id}
      position="right"
      size="extra_large"
      wrapper_class="flex max-w-screen flex-col"
      content_class="flex min-h-0 flex-1 flex-col"
      overlay_class="hidden"
      title="Station"
      show
      data-close={JS.patch(@close_href)}
      on_hide={JS.patch(@close_href)}
      on_hide_away={JS.exec("data-close", to: @unless_on_a_tile)}
    >
      <article
        aria-labelledby="floor-station-drawer-name"
        class="flex min-h-0 flex-1 flex-col gap-1 px-2 wrap-anywhere"
      >
        <.mishka_h3 id="floor-station-drawer-name" size="text-xl" font_weight="font-bold">
          {@station.title || @station.name}
        </.mishka_h3>
        <div id={"floor-station-drawer-body-#{@station.id}"} class="min-h-0 flex-1 overflow-y-auto">
          <div class="space-y-5 pr-3 pb-4">
            <div class="space-y-1">
              <.mishka_p :if={@station.title} class="text-(--muted)">{@station.name}</.mishka_p>
              <.mishka_badge :if={@station.root?} size="extra_small" color="primary" variant="outline">
                Root of its group
              </.mishka_badge>
            </div>
            <.part id="floor-station-drawer-group" label="Group">
              <.mishka_p>{@station.group}</.mishka_p>
            </.part>
            <.part :if={@station.job} id="floor-station-drawer-job" label="Job">
              <.mishka_p>
                <span class="block whitespace-pre-line">{@station.job}</span>
              </.mishka_p>
            </.part>
            <.part :if={@station.profiles != []} id="floor-station-drawer-profiles" label="Profiles">
              <ul class="space-y-2">
                <li
                  :for={profile <- @station.profiles}
                  class="rounded-(--panel-radius) border border-(--hairline) p-3"
                >
                  <.mishka_p font_weight="font-semibold">{profile.name}</.mishka_p>
                  <dl class="grid grid-cols-[max-content_minmax(0,1fr)] gap-x-4 text-sm">
                    <dt class="text-(--muted)">Harness</dt>
                    <dd>{profile.harness}</dd>
                    <dt class="text-(--muted)">Model</dt>
                    <dd>{profile.model}</dd>
                  </dl>
                </li>
              </ul>
            </.part>
            <.part :if={@station.skills != []} id="floor-station-drawer-skills" label="Skills">
              <div class="flex flex-wrap gap-1.5">
                <.mishka_badge :for={skill <- @station.skills} color="primary" variant="outline">
                  {skill}
                </.mishka_badge>
              </div>
            </.part>
          </div>
        </div>
      </article>
    </.mishka_drawer>
    """
  end

  attr :id, :string, required: true
  attr :label, :string, required: true
  slot :inner_block, required: true

  defp part(assigns) do
    ~H"""
    <section id={@id} aria-labelledby={"#{@id}-label"} class="space-y-1.5">
      <.mishka_h4 id={"#{@id}-label"} size="text-[12.5px]" font_weight="font-semibold">
        {@label}
      </.mishka_h4>
      {render_slot(@inner_block)}
    </section>
    """
  end
end
