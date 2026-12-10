defmodule MataraWeb.Rest.V1.ItemJSON do
  alias MataraWeb.WorkJson

  def index(%{page: page, current_scope: scope}),
    do: %{page | data: Enum.map(page.data, &WorkJson.work_item_list_entry(&1, scope))}

  def show(%{item: item, current_scope: scope}),
    do: %{data: WorkJson.work_item_detail(item, scope)}

  def children(%{page: page}), do: %{page | data: Enum.map(page.data, &WorkJson.child/1)}

  def item(%{item: item}), do: %{data: WorkJson.work_item(item)}

  def act(%{item: item, push_back_view: nil}), do: item(%{item: item})

  def act(%{item: item, push_back_view: view}),
    do: %{data: Map.put(WorkJson.work_item(item), :handoff_rounds, view.handoff_rounds)}
end
