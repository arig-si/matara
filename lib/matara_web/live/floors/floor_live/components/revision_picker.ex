defmodule MataraWeb.Floors.FloorLive.Components.RevisionPicker do
  @moduledoc false
  use MataraWeb, :html

  import MataraWeb.Components.MishkaBadge, only: [mishka_badge: 1]
  import MataraWeb.Components.MishkaButton, only: [mishka_button: 1]
  import MataraWeb.Components.MishkaDropdown, only: [mishka_dropdown: 1]

  attr :data, :map, required: true

  def revision_picker(assigns) do
    ~H"""
    <nav id="floor-revision-switch" aria-label="Revisions">
      <.mishka_dropdown
        id="floor-revision-picker"
        position="bottom"
        rounded="medium"
        padding="small"
        space="extra_small"
        width="w-fit"
      >
        <:trigger>
          <.mishka_button
            type="button"
            variant="outline"
            color="natural"
            size="small"
            rounded="rounded-control"
            right_icon="hero-chevron-down"
          >
            Switch Revision
          </.mishka_button>
        </:trigger>
        <:content class="max-h-80 overflow-y-auto">
          <ul class="space-y-1">
            <li :for={item <- @data.items}>
              <.link
                patch={~p"/floors/#{@data.floor_id}?revision=#{item.number}"}
                aria-current={item.number == @data.selected && "page"}
                class="theme-link flex items-center gap-2 py-1 whitespace-nowrap aria-[current=page]:font-bold"
              >
                Revision {item.number}
                <.mishka_badge
                  :if={item.default?}
                  size="extra_small"
                  color="natural"
                  variant="outline"
                >
                  Default
                </.mishka_badge>
                <.mishka_badge :if={item.frozen?} size="extra_small" color="natural" variant="outline">
                  Frozen
                </.mishka_badge>
              </.link>
            </li>
          </ul>
          <button
            :if={@data.more?}
            id="floor-more-revisions"
            type="button"
            class="theme-link block py-1"
            phx-click="more_revisions"
          >
            Show older Revisions
          </button>
        </:content>
      </.mishka_dropdown>
    </nav>
    """
  end
end
