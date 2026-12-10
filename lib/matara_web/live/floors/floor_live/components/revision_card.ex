defmodule MataraWeb.Floors.FloorLive.Components.RevisionCard do
  @moduledoc false
  use MataraWeb, :html

  import MataraWeb.Components.MishkaTypography, only: [mishka_h2: 1]

  alias MataraWeb.Components.MishkaCard
  alias MataraWeb.Floors.FloorLive.Components.Marks
  alias MataraWeb.Floors.FloorLive.Components.References
  alias MataraWeb.Floors.FloorLive.Components.RevisionPicker
  alias MataraWeb.Floors.FloorLive.Components.Settings
  alias MataraWeb.Floors.FloorLive.Components.ShapeSketch
  alias MataraWeb.Floors.FloorLive.Components.Skills

  attr :switch, :map, required: true
  attr :contents, :map, required: true
  attr :station_href, :any, required: true
  attr :open_station_id, :string, default: nil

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
          <Marks.marks default?={@current.default?} frozen?={@current.frozen?} />
        </div>
        <RevisionPicker.revision_picker data={@switch} />
      </header>
      <Settings.settings data={@contents.settings} />
      <ShapeSketch.shape_sketch
        shape={@contents.shape}
        station_href={@station_href}
        open_station_id={@open_station_id}
      />
      <Skills.skills skills={@contents.skills} />
      <References.references secrets={@contents.secrets} extensions={@contents.extensions} />
    </MishkaCard.mishka_card>
    """
  end
end
