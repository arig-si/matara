defmodule MataraWeb.Work.WorkOrderLive.Data.Review do
  @moduledoc false

  def stretches(source, item_id) do
    source.stretches
    |> Map.get(item_id, %{states: []})
    |> Map.fetch!(:states)
    |> Enum.filter(&(&1.state == "in_review"))
    |> Enum.map(&{&1.from, &1.to})
  end

  def since(source, item_id) do
    source |> stretches(item_id) |> Enum.find_value(fn {from, to} -> is_nil(to) && from end)
  end
end
