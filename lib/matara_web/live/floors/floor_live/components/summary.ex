defmodule MataraWeb.Floors.FloorLive.Components.Summary do
  @moduledoc false
  use MataraWeb, :html

  import MataraWeb.Components.MishkaTypography, only: [mishka_h1: 1, mishka_p: 1]

  alias MataraWeb.Components.MishkaCard
  alias MataraWeb.Components.Molecules.Fact

  attr :data, :map, required: true

  def summary(assigns) do
    ~H"""
    <MishkaCard.mishka_card
      padding="extra_large"
      rounded="medium"
      class="space-y-3 md:space-y-4 wrap-anywhere"
      id="floor-summary"
      aria-labelledby="floor-summary-title"
    >
      <.mishka_p size="text-[13px]" class="text-(--muted)">
        <.link navigate={~p"/floors"} class="theme-link">Floors</.link>
      </.mishka_p>
      <.mishka_h1
        id="floor-summary-title"
        size="text-[26px] md:text-4xl"
        font_weight="font-extrabold"
        class="leading-tight text-balance min-w-0"
      >
        {@data.name}
      </.mishka_h1>
      <.mishka_p id="floor-default-revision" size="text-[13px]" class="text-(--muted)">
        Default Revision {@data.default_revision_number}
      </.mishka_p>
      <Fact.facts orientation="responsive">
        <Fact.fact id="floor-revisions-count" label="Revisions" value={to_string(@data.revisions)} />
        <Fact.fact
          id="floor-stations-count"
          label="Stations in the default Revision"
          value={to_string(@data.stations)}
        />
        <Fact.fact
          id="floor-open-work-orders"
          label="Open Work Orders"
          value={to_string(@data.open)}
          note={@data.needs_you > 0 && "#{@data.needs_you} need you"}
        />
      </Fact.facts>
    </MishkaCard.mishka_card>
    """
  end
end
