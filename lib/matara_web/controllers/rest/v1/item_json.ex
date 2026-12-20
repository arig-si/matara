defmodule MataraWeb.Rest.V1.ItemJSON do
  import MataraWeb.Rest.ViewHelpers, only: [as_page: 2, render: 2]

  alias Matara.OpenApiSchema.ChildWorkItemResponse
  alias Matara.OpenApiSchema.WorkItemDetailResponse
  alias Matara.OpenApiSchema.WorkItemListEntryResponse
  alias Matara.OpenApiSchema.WorkItemResponse
  alias Matara.OpenApiSchema.WorkItemStatusResponse

  def index(%{page: page}),
    do: %{page | data: Enum.map(page.data, &with_status(&1, WorkItemListEntryResponse))}

  def show(%{status: status}), do: %{data: with_status(status, WorkItemDetailResponse)}

  def children(%{page: page}), do: as_page(page, ChildWorkItemResponse)

  def item(%{item: item, status: status}),
    do: %{data: with_status({item, status}, WorkItemResponse)}

  def with_status({item, status}, schema),
    do: item |> render(schema) |> Map.merge(render(status, WorkItemStatusResponse))
end
