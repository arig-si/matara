defmodule MataraWeb.Floors.FloorLive.Components.RevisionSwitch do
  @moduledoc false
  use MataraWeb, :html

  import MataraWeb.Components.MishkaBadge, only: [mishka_badge: 1]
  import MataraWeb.Components.MishkaButton, only: [mishka_button: 1, mishka_button_link: 1]

  attr :data, :map, required: true

  def revision_switch(assigns) do
    ~H"""
    <nav id="floor-revision-switch" aria-label="Revisions" class="flex flex-wrap items-center gap-2">
      <.mishka_button_link
        :for={item <- @data.items}
        patch={~p"/floors/#{@data.floor_id}?revision=#{item.number}"}
        aria-current={item.number == @data.selected && "page"}
        variant={if item.number == @data.selected, do: "default", else: "outline"}
        color={if item.number == @data.selected, do: "primary", else: "natural"}
        size="small"
        rounded="rounded-control"
      >
        Revision {item.number}
        <.mishka_badge :if={item.default?} size="extra_small" color="natural" variant="base">
          Default
        </.mishka_badge>
        <.mishka_badge :if={item.frozen?} size="extra_small" color="natural" variant="base">
          Frozen
        </.mishka_badge>
      </.mishka_button_link>
      <.mishka_button
        :if={@data.more?}
        id="floor-more-revisions"
        type="button"
        variant="transparent"
        color="primary"
        size="small"
        rounded="rounded-control"
        phx-click="more_revisions"
      >
        Show older Revisions
      </.mishka_button>
    </nav>
    """
  end
end
