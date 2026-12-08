defmodule MataraWeb.WorkOrderPage.RequestElements do
  @moduledoc false
  use Phoenix.Component

  attr :id, :string, required: true
  attr :label, :string, required: true
  attr :class, :any, default: nil
  slot :inner_block, required: true

  def section(assigns) do
    ~H"""
    <section class={["wop-request-section", @class]} aria-labelledby={"#{@id}-label"}>
      <h3 id={"#{@id}-label"} class="theme-label">{@label}</h3>
      {render_slot(@inner_block)}
    </section>
    """
  end
end
