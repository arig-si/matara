defmodule MataraWeb.Rest.V1.OrderJSON do
  import MataraWeb.Rest.ViewHelpers, only: [as_data: 2, as_history: 2, as_page: 2]

  alias Matara.OpenApiSchema.WorkOrderHistoryEntryResponse
  alias Matara.OpenApiSchema.WorkOrderResponse

  def index(%{page: page}), do: as_page(page, WorkOrderResponse)

  def show(%{work_order: work_order}), do: as_data(work_order, WorkOrderResponse)

  def history(%{page: page}), do: as_history(page, WorkOrderHistoryEntryResponse)
end
