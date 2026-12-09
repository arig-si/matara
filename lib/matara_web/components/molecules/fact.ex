defmodule MataraWeb.Components.Molecules.Fact do
  @moduledoc false
  use Phoenix.Component

  import MataraWeb.Components.MishkaStat, only: [mishka_stat: 1, mishka_stat_group: 1]

  attr :orientation, :string, default: "vertical"
  attr :divider, :boolean, default: true
  attr :class, :any, default: nil
  attr :rest, :global
  slot :inner_block, required: true

  def facts(assigns) do
    ~H"""
    <.mishka_stat_group
      orientation={@orientation}
      divider={@divider}
      variant="base"
      rounded="rounded-(--panel-radius)"
      class={@class}
      {@rest}
    >
      {render_slot(@inner_block)}
    </.mishka_stat_group>
    """
  end

  attr :label, :string, required: true
  attr :value, :string, required: true
  attr :flag, :string, default: nil
  attr :note, :string, default: nil
  attr :size, :string, default: "medium"
  attr :rest, :global
  slot :inner_block

  def fact(assigns) do
    ~H"""
    <.mishka_stat
      title={@label}
      value={@value}
      description={@flag || @note}
      color={if @flag, do: "warning", else: "natural"}
      padding="small"
      size={@size}
      font_weight="font-bold"
      {@rest}
    >
      {render_slot(@inner_block)}
    </.mishka_stat>
    """
  end
end
