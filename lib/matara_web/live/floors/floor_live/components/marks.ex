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
      <.mishka_icon name="hero-lock-closed" class="size-4" />
      <span class="sr-only">Frozen</span>
    </span>
    <span :if={!@frozen?} class="inline-flex" title="Editable">
      <.mishka_icon name="hero-lock-open" class="size-4" />
      <span class="sr-only">Editable</span>
    </span>
    """
  end
end
