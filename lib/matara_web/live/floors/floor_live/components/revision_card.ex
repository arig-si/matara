defmodule MataraWeb.Floors.FloorLive.Components.RevisionCard do
  @moduledoc false
  use MataraWeb, :html

  import MataraWeb.Components.MishkaBadge, only: [mishka_badge: 1]
  import MataraWeb.Components.MishkaTypography, only: [mishka_h2: 1]

  alias MataraWeb.Components.MishkaCard

  alias MataraWeb.Floors.FloorLive.Components.{
    References,
    RevisionPicker,
    Settings,
    Skills,
    StationGroups
  }

  attr :switch, :map, required: true
  attr :contents, :map, required: true

  def revision_card(assigns) do
    assigns =
      assign(
        assigns,
        :current,
        Enum.find(assigns.switch.items, &(&1.number == assigns.switch.selected))
      )

    ~H"""
    <MishkaCard.mishka_card
      padding="extra_large"
      rounded="medium"
      class="space-y-4 wrap-anywhere"
      id="floor-revision"
      aria-labelledby="floor-revision-title"
    >
      <header class="flex flex-wrap items-center justify-between gap-3">
        <div class="flex flex-wrap items-center gap-2">
          <.mishka_h2 id="floor-revision-title" size="text-xl" font_weight="font-bold">
            Revision {@current.number}
          </.mishka_h2>
          <.mishka_badge :if={@current.default?} size="extra_small" color="natural" variant="outline">
            Default
          </.mishka_badge>
          <.mishka_badge :if={@current.frozen?} size="extra_small" color="natural" variant="outline">
            Frozen
          </.mishka_badge>
        </div>
        <RevisionPicker.revision_picker data={@switch} />
      </header>
      <Settings.settings data={@contents.settings} />
      <StationGroups.station_groups groups={@contents.groups} station_count={@contents.station_count} />
      <Skills.skills skills={@contents.skills} />
      <References.references secrets={@contents.secrets} extensions={@contents.extensions} />
    </MishkaCard.mishka_card>
    """
  end
end
