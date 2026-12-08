defmodule MataraWeb.Components.Layouts.PageContainer do
  @moduledoc false
  use Phoenix.Component

  attr :class, :any, default: nil
  attr :rest, :global
  slot :inner_block, required: true

  def page_container(assigns) do
    ~H"""
    <div class={["page-container", @class]} {@rest}>{render_slot(@inner_block)}</div>
    """
  end
end
