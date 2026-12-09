defmodule MataraWeb.Floors.FloorLive.Components.Marks do
  @moduledoc false
  use Phoenix.Component

  import MataraWeb.Components.MishkaIcon, only: [mishka_icon: 1]

  attr :default?, :boolean, required: true
  attr :frozen?, :boolean, required: true

  def marks(assigns) do
    ~H"""
    <span :if={@default?} class="inline-flex" title="Default">
      <.mishka_icon name="hero-star-solid" class="size-4" />
      <span class="sr-only">Default</span>
    </span>
    <span :if={@frozen?} class="inline-flex" title="Frozen">
      <svg
        xmlns="http://www.w3.org/2000/svg"
        viewBox="0 0 24 24"
        fill="none"
        stroke="currentColor"
        stroke-width="1.8"
        stroke-linecap="round"
        stroke-linejoin="round"
        class="size-4"
        aria-hidden="true"
      >
        <path d="M12 2v20M3.34 7l17.32 10M3.34 17 20.66 7" />
        <path d="m9.5 3.8 2.5 2.2 2.5-2.2M9.5 20.2l2.5-2.2 2.5 2.2" />
      </svg>
      <span class="sr-only">Frozen</span>
    </span>
    """
  end
end
