defmodule MataraWeb.WorkOrderPage.Outcome do
  @moduledoc false
  use Phoenix.Component

  alias MataraWeb.WorkOrderPage.Placeholder

  attr :data, :any, required: true

  def outcome(assigns) do
    ~H"""
    <Placeholder.box id="work-order-outcome" label="Outcome" class="wop-outcome" data={@data} />
    """
  end
end
