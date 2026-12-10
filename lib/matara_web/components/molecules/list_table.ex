defmodule MataraWeb.Components.Molecules.ListTable do
  @moduledoc false
  use Phoenix.Component

  alias MataraWeb.Components.MishkaTable
  alias MataraWeb.Components.MishkaTypography

  attr :id, :string, required: true
  attr :label, :string, required: true

  slot :header, required: true do
    attr :class, :any
  end

  slot :inner_block, required: true

  def list_table(assigns) do
    ~H"""
    <MishkaTable.mishka_table
      id={@id}
      border="none"
      header_border="extra_small"
      rows_border="extra_small"
      aria-label={@label}
      tabindex="0"
      class="min-w-3xl"
    >
      <:header :for={header <- @header} class={header[:class]}>{render_slot(header)}</:header>
      {render_slot(@inner_block)}
    </MishkaTable.mishka_table>
    """
  end

  attr :title, :string, required: true
  slot :inner_block, required: true

  def empty_state(assigns) do
    ~H"""
    <div class="space-y-2">
      <MishkaTypography.mishka_h2 size="text-lg" font_weight="font-bold">
        {@title}
      </MishkaTypography.mishka_h2>
      {render_slot(@inner_block)}
    </div>
    """
  end
end
