defmodule MataraWeb.Rest.V1.ItemJSON do
  import MataraWeb.Rest.ViewHelpers, only: [as_data: 2, as_page: 2]

  alias Matara.OpenApiSchema.ChildWorkItemResponse
  alias Matara.OpenApiSchema.WorkItemDetailResponse
  alias Matara.OpenApiSchema.WorkItemListEntryResponse
  alias Matara.OpenApiSchema.WorkItemResponse

  def index(%{page: page}), do: as_page(page, WorkItemListEntryResponse)
  def show(%{item: item}), do: as_data(item, WorkItemDetailResponse)
  def children(%{page: page}), do: as_page(page, ChildWorkItemResponse)
  def item(%{item: item}), do: as_data(item, WorkItemResponse)
end
