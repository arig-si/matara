defmodule MataraWeb.Rest.V1.ItemJSON do
  alias MataraWeb.Shared.Views.WorkItem

  def index(%{page: page}), do: %{page | data: Enum.map(page.data, &WorkItem.list_entry/1)}

  def show(%{status: status}), do: %{data: WorkItem.detail(status)}

  def children(%{page: page}), do: %{page | data: Enum.map(page.data, &WorkItem.child/1)}

  def item(%{item: item} = assigns), do: %{data: WorkItem.summary(item, assigns[:run])}
end
