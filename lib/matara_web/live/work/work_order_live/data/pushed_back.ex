defmodule MataraWeb.Work.WorkOrderLive.Data.PushedBack do
  @moduledoc false

  def stretches(source, item_id) do
    source.stretches
    |> Map.get(item_id, %{states: []})
    |> Map.fetch!(:states)
    |> Enum.filter(&(&1.state == "pushed_back"))
    |> Enum.map(&{&1.from, &1.to})
  end

  def since(source, item_id) do
    source |> stretches(item_id) |> Enum.find_value(fn {from, to} -> is_nil(to) && from end)
  end

  def open(%{push_backs: rounds}), do: rounds |> List.last() |> open_round()

  defp open_round(%{reply: nil} = round), do: round
  defp open_round(_round), do: nil
end
