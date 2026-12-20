defmodule MataraWeb.Rest.V1.ItemJSON do
  alias MataraWeb.WorkJson

  def index(%{page: page, runs: runs, waiting: waiting}) do
    entries =
      for item <- page.data,
          do: WorkJson.work_item_list_entry(item, runs[item.id], MapSet.member?(waiting, item.id))

    %{page | data: entries}
  end

  def show(%{item: item, run: run, approval_waiting: approval_waiting}),
    do: %{data: WorkJson.work_item_detail(item, run, approval_waiting)}

  def children(%{page: page}), do: %{page | data: Enum.map(page.data, &WorkJson.child/1)}

  def item(%{item: item} = assigns), do: %{data: WorkJson.work_item(item, assigns[:run])}
end
