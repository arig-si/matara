defmodule MataraWeb.Floors.FloorLive.Components.Panel do
  @moduledoc false
  use Phoenix.Component

  import MataraWeb.Components.MishkaTypography, only: [mishka_h2: 1]

  alias MataraWeb.Components.MishkaCard

  attr :id, :string, required: true
  attr :title, :string, required: true
  slot :inner_block, required: true

  def panel(assigns) do
    ~H"""
    <MishkaCard.mishka_card
      padding="extra_large"
      rounded="medium"
      class="space-y-3 wrap-anywhere"
      id={@id}
      aria-labelledby={"#{@id}-title"}
    >
      <.mishka_h2 id={"#{@id}-title"} size="text-lg" font_weight="font-bold">{@title}</.mishka_h2>
      {render_slot(@inner_block)}
    </MishkaCard.mishka_card>
    """
  end
end
