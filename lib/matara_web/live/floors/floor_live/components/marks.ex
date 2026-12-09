defmodule MataraWeb.Floors.FloorLive.Components.Marks do
  @moduledoc false
  use Phoenix.Component

  import MataraWeb.Components.MishkaIcon, only: [mishka_icon: 1]

  attr :default?, :boolean, required: true
  attr :frozen?, :boolean, required: true

  def marks(assigns) do
    ~H"""
    <.lock frozen?={@frozen?} />
    <.star :if={@default?} />
    """
  end

  attr :frozen?, :boolean, required: true

  def lock(assigns) do
    ~H"""
    <span class="inline-flex shrink-0" title={if @frozen?, do: "Frozen", else: "Editable"}>
      <.mishka_icon name={if @frozen?, do: "hero-lock-closed", else: "hero-lock-open"} class="size-4" />
      <span class="sr-only">{if @frozen?, do: "Frozen", else: "Editable"}</span>
    </span>
    """
  end

  def star(assigns) do
    ~H"""
    <span class="inline-flex shrink-0" title="Default">
      <.mishka_icon name="hero-star-solid" class="size-4" />
      <span class="sr-only">Default</span>
    </span>
    """
  end
end
