defmodule MataraWeb.Work.WorkOrderLive.Data.Stops do
  @moduledoc false

  alias MataraWeb.Work.WorkOrderLive.Data.EventFacts

  def of_customer_asks(source) do
    asks = Map.new(source.asks, &{&1.id, &1})
    stops = EventFacts.ask_stops(source.events)

    for ask <- source.asks, ask.asked_to.kind == "user", into: %{} do
      {ask.id, find(ask, asks, stops, 5)}
    end
  end

  defp find(_ask, _asks, _stops, 0), do: nil
  defp find(nil, _asks, _stops, _depth), do: nil

  defp find(ask, asks, stops, depth) do
    case Map.fetch(stops, ask.id) do
      {:ok, item_id} -> %{item_id: item_id, open?: ask.state == "open"}
      :error -> find(Map.get(asks, ask.regarding_id), asks, stops, depth - 1)
    end
  end
end
