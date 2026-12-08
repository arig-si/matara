defmodule MataraWeb.Work.WorkOrderLive.Data.Source do
  @moduledoc false

  alias Matara.{Input, Revisions, Work}
  alias MataraWeb.Work.WorkOrderLive.Data.EventFacts

  @page %{"limit" => 100}

  def load(scope, work_order_id, selected_work_item_id) do
    with {:ok, id} <- Input.parse_uuid(work_order_id),
         {:ok, order} <- Work.get_order(scope, id) do
      topology = Revisions.revision_topology(order.revision_id)
      items = all(&Work.list_items(scope, id, &1))
      events = all(&Work.list_events(scope, id, &1))

      {:ok,
       %{
         order: order,
         floor: topology.floor,
         station_names: topology.names,
         items: items,
         root: root_item(scope, order),
         asks: all(&Work.list_asks(scope, id, &1)),
         open_customer_asks: all(&Work.list_addressed_open_asks(scope, id, &1)),
         events: events,
         stretches: EventFacts.stretches(events),
         ask_log: EventFacts.ask_log(events),
         send_backs: EventFacts.send_backs(events),
         push_backs: EventFacts.push_backs(events, order.root_item_id),
         holds: EventFacts.holds(events),
         deliveries: EventFacts.deliveries(events, order.root_item_id),
         selected: selected(scope, items, selected_work_item_id)
       }}
    else
      _ -> {:error, :not_found}
    end
  end

  defp root_item(scope, order) do
    case Work.get_item(scope, order.root_item_id) do
      {:ok, root} -> root
      _ -> nil
    end
  end

  defp selected(scope, items, id) do
    with id when is_binary(id) <- id,
         %{id: id} <- Enum.find(items, &(&1.id == id)),
         {:ok, detail} <- Work.get_item(scope, id) do
      detail
    else
      _ -> nil
    end
  end

  defp all(list) do
    @page
    |> Stream.unfold(fn
      nil ->
        nil

      params ->
        {:ok, page} = list.(params)
        {page.data, page.next_after && Map.put(@page, "after", page.next_after)}
    end)
    |> Enum.flat_map(& &1)
  end
end
