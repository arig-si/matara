defmodule MataraWeb.WorkOrderPage.WorkItemDetails do
  @moduledoc false
  use Phoenix.Component

  alias MataraWeb.WorkOrderPage.Placeholder

  attr :data, :any, required: true

  def work_item_details(assigns) do
    ~H"""
    <Placeholder.box
      id="work-order-work-item-details"
      label="Work Item details"
      class="wop-work-item-details"
      data={@data}
    />
    """
  end
end
