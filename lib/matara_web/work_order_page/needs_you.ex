defmodule MataraWeb.WorkOrderPage.NeedsYou do
  @moduledoc false
  use Phoenix.Component

  alias MataraWeb.WorkOrderPage.Placeholder

  attr :data, :any, required: true

  def needs_you(assigns) do
    ~H"""
    <Placeholder.box id="work-order-needs-you" label="Needs you" class="wop-needs-you" data={@data} />
    """
  end
end
