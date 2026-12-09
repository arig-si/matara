defmodule MataraWeb.Floors.FloorLive.Components.Section do
  @moduledoc false
  use Phoenix.Component

  import MataraWeb.Components.MishkaDivider, only: [mishka_divider: 1]
  import MataraWeb.Components.MishkaTypography, only: [mishka_h3: 1]

  attr :id, :string, required: true
  attr :title, :string, required: true
  slot :inner_block, required: true

  def section(assigns) do
    ~H"""
    <section id={@id} aria-labelledby={"#{@id}-title"} class="space-y-3">
      <.mishka_divider margin="medium" />
      <.mishka_h3 id={"#{@id}-title"} size="text-base" font_weight="font-bold">{@title}</.mishka_h3>
      {render_slot(@inner_block)}
    </section>
    """
  end
end
