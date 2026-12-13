defmodule MataraWeb.Rest.V1.ItemJSON do
  alias MataraWeb.WorkJson

  def index(%{page: page}),
    do: %{page | data: Enum.map(page.data, &WorkJson.work_item_list_entry/1)}

  def show(%{item: item}), do: %{data: WorkJson.work_item_detail(item)}

  def children(%{page: page}), do: %{page | data: Enum.map(page.data, &WorkJson.child/1)}

  def item(%{item: item} = assigns), do: %{data: WorkJson.work_item(item, assigns[:run])}
end
