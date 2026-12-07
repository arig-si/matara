defmodule MataraWeb.WorkOrderPage.Timeline do
  @moduledoc false
  use Phoenix.Component

  alias MataraWeb.WorkOrderPage.Placeholder

  attr :data, :any, required: true

  def timeline(assigns) do
    ~H"""
    <Placeholder.box id="work-order-timeline" label="Timeline" class="wop-timeline" data={@data} />
    """
  end
end
