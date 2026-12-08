defmodule MataraWeb.Components.Molecules.Fact do
  @moduledoc false
  use Phoenix.Component

  attr :class, :any, default: nil
  attr :rest, :global
  slot :inner_block, required: true

  def facts(assigns) do
    ~H"""
    <div class={["facts", @class]} {@rest}>{render_slot(@inner_block)}</div>
    """
  end

  attr :label, :string, required: true
  attr :flag, :string, default: nil
  attr :rest, :global
  slot :inner_block, required: true
  slot :below

  def fact(assigns) do
    ~H"""
    <div class="fact" data-flagged={!!@flag} {@rest}>
      <span class="fact-label">{@label}</span>
      <strong>{render_slot(@inner_block)}</strong>
      <span :if={@flag} class="fact-flag">{@flag}</span>
      <span :if={@below != []} class="fact-below">{render_slot(@below)}</span>
    </div>
    """
  end
end
