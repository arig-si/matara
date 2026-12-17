defmodule MataraWeb.Work.WorkOrderLive.Data.Gantt do
  @moduledoc false

  alias MataraWeb.Work.WorkOrderLive.Data.Blocked
  alias MataraWeb.Work.WorkOrderLive.Data.Pause

  def build(source) do
    %{order: order, stretches: stretches} = source
    root_stretches = Map.fetch!(stretches, order.root_item_id)

    work_items =
      source.items
      |> Enum.map(&work_item(&1, source))
      |> Enum.sort_by(&{not &1.root?, DateTime.to_unix(&1.started_at, :microsecond), &1.id})

    %{
      shown?:
        Enum.any?(stretches, fn {_id, s} -> s.working != [] end) or
          Enum.any?(work_items, &(&1.blocks != [])),
      order_id: order.id,
      selected_id: source.selected && source.selected.id,
      started_at: hd(source.events).at,
      ended_at: root_stretches.ended_at,
      now: if(root_stretches.ended_at, do: nil, else: DateTime.utc_now()),
      work_items: work_items
    }
  end

  defp work_item(item, source) do
    stretches = Map.get(source.stretches, item.id, %{states: [], working: [], ended_at: nil})
    paused_at = item.state == "paused" && Pause.paused_at(source, item.id)
    worked? = stretches.working != [] or Blocked.stretches(source, item.id) != []

    %{
      id: item.id,
      parent_id: item.parent_id,
      root?: item.id == source.order.root_item_id,
      title: item.title,
      station: Map.get(source.station_names, item.station_id),
      state: item.state,
      started_at: started_at(stretches, source),
      ended_at: stretches.ended_at,
      states: stretches.states,
      working: stretches.working,
      paused_at: paused_at,
      blocked?: Blocked.blocked?(item),
      blocked_at: worked? && Blocked.blocked_at(source, item),
      blocks: if(worked?, do: Blocked.stretches(source, item.id), else: []),
      asks: asks(item, source),
      send_backs: Map.get(source.send_backs, item.id, []),
      own_spend_nano: item.own_spend_nano
    }
  end

  defp started_at(%{states: [%{from: from} | _]}, _source), do: from
  defp started_at(_stretches, source), do: hd(source.events).at

  defp asks(item, source) do
    for_result =
      for ask <- source.asks, ask.item_id == item.id do
        log = Map.get(source.ask_log, ask.id, %{})

        %{
          id: ask.id,
          state: ask.state,
          asked_at: log[:asked_at],
          asked_by: log[:asked_by],
          to: recipient(ask.asked_to, source.station_names),
          text: ask.text,
          answer: ask.answer,
          answered_at: ask.answered_at
        }
      end

    Enum.sort_by(for_result, &(&1.asked_at && DateTime.to_unix(&1.asked_at, :microsecond)))
  end

  defp recipient(%{kind: "user"}, _names), do: "you"
  defp recipient(%{kind: "station", id: id}, names), do: Map.get(names, id)
end
