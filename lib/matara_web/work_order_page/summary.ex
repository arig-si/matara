defmodule MataraWeb.WorkOrderPage.Summary do
  @moduledoc false
  use Phoenix.Component

  alias MataraWeb.WorkOrderPage.Placeholder

  attr :data, :any, required: true

  def summary(assigns) do
    ~H"""
    <Placeholder.box id="work-order-summary" label="Summary" class="wop-summary" data={@data} />
    """
  end
end
