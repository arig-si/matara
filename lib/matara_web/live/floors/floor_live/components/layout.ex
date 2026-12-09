defmodule MataraWeb.Floors.FloorLive.Components.Layout do
  @moduledoc false
  use Phoenix.Component

  import MataraWeb.Components.MishkaLayout, only: [mishka_grid: 1]

  slot :summary, required: true
  slot :switch, required: true
  slot :settings, required: true
  slot :station_groups, required: true
  slot :skills, required: true
  slot :references, required: true

  def page(assigns) do
    ~H"""
    <.mishka_grid cols="grid-cols-[minmax(0,1fr)]" gap="gap-(--panel-gap)" class="pb-10">
      <div id="floor-cell-summary" class="min-w-0">{render_slot(@summary)}</div>
      <div id="floor-cell-switch" class="min-w-0">{render_slot(@switch)}</div>
      <div id="floor-cell-settings" class="min-w-0">{render_slot(@settings)}</div>
      <div id="floor-cell-station-groups" class="min-w-0">{render_slot(@station_groups)}</div>
      <div id="floor-cell-skills" class="min-w-0">{render_slot(@skills)}</div>
      <div id="floor-cell-references" class="min-w-0">{render_slot(@references)}</div>
    </.mishka_grid>
    """
  end
end
