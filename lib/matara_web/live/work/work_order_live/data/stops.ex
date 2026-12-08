defmodule MataraWeb.Work.WorkOrderLive.Data.Stops do
  @moduledoc false

  def of_customer_asks(source) do
    asks = Map.new(source.asks, &{&1.id, &1})

    for ask <- source.asks, ask.asked_to.kind == "user", into: %{} do
      {ask.id, find(ask, asks, 5)}
    end
  end

  defp find(nil, _asks, _depth), do: nil
  defp find(_ask, _asks, 0), do: nil

  defp find(%{wait: true} = ask, _asks, _depth),
    do: %{item_id: ask.asking_item_id, open?: ask.state == "open"}

  defp find(ask, asks, depth), do: find(Map.get(asks, ask.regarding_id), asks, depth - 1)
end
