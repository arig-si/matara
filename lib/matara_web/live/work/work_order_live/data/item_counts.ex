defmodule MataraWeb.Work.WorkOrderLive.Data.ItemCounts do
  @moduledoc false

  alias MataraWeb.Work.WorkOrderLive.Data.{Hold, Pause, Stops}

  def build(%{items: items} = source) do
    %{
      total: length(items),
      done: Enum.count(items, &(&1.state in ["accepted", "cancelled"])),
      now: now(source)
    }
  end

  defp now(%{stretches: stretches, order: order} = source) do
    if Map.fetch!(stretches, order.root_item_id).ended_at do
      []
    else
      [
        {"working", Enum.count(source.items, &working?(&1, source))},
        {"waiting for you", waiting_for_you(source)},
        {"on hold", length(Hold.held_items(source))},
        {"paused", length(Pause.paused_items(source))}
      ]
      |> Enum.reject(fn {_label, count} -> count == 0 end)
    end
  end

  defp working?(item, source) do
    item.state == "in_work" and not Hold.held?(item) and
      match?([_ | _], get_in(source.stretches, [item.id, :working]) || [])
  end

  defp waiting_for_you(source) do
    stops = Stops.of_customer_asks(source)

    asking =
      for ask <- source.open_customer_asks, %{item_id: id} <- [stops[ask.id]], do: id

    root = source.order.root_item_id
    root_waiting = if source.root.state in ["in_review", "pushed_back"], do: [root], else: []
    (asking ++ root_waiting) |> Enum.uniq() |> length()
  end
end
