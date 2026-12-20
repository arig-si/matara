defmodule MataraWeb.Rest.V1.OrderJSON do
  import MataraWeb.Rest.ViewHelpers, only: [as_data: 2, as_page: 2]

  alias Matara.OpenApiSchema.WorkOrderResponse
  alias MataraWeb.WorkJson

  def index(%{page: page}), do: as_page(page, WorkOrderResponse)

  def show(%{work_order: work_order}), do: as_data(work_order, WorkOrderResponse)

  def history(%{page: page}), do: %{page | data: Enum.map(page.data, &WorkJson.history_entry/1)}
end
