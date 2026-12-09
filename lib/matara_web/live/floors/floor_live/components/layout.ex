defmodule MataraWeb.Floors.FloorLive.Components.Layout do
  @moduledoc false
  use Phoenix.Component

  import MataraWeb.Components.MishkaLayout, only: [mishka_grid: 1]

  slot :summary, required: true
  slot :revision, required: true

  def page(assigns) do
    ~H"""
    <.mishka_grid cols="grid-cols-[minmax(0,1fr)]" gap="gap-(--panel-gap)" class="pb-10">
      <div id="floor-cell-summary" class="min-w-0">{render_slot(@summary)}</div>
      <div id="floor-cell-revision" class="min-w-0">{render_slot(@revision)}</div>
    </.mishka_grid>
    """
  end
end
