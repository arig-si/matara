defmodule MataraWeb.Work.WorkOrderLive.Data.Gantt do
  @moduledoc false

  alias MataraWeb.Work.WorkOrderLive.Data.Blocked
  alias MataraWeb.Work.WorkOrderLive.Data.Pause
  alias MataraWeb.Work.WorkOrderLive.Data.PushedBack
  alias MataraWeb.Work.WorkOrderLive.Data.Review
  alias MataraWeb.Work.WorkOrderLive.Data.Stops

  def build(source) do
    %{order: order, stretches: stretches} = source
    root_stretches = Map.fetch!(stretches, order.root_item_id)
    needs_you = needs_you(source)

    work_items =
      source.items
      |> Enum.map(&work_item(&1, source, needs_you))
      |> Enum.sort_by(&{not &1.root?, DateTime.to_unix(&1.started_at, :microsecond), &1.id})

    root_row = Enum.find(work_items, & &1.root?)

    %{
      shown?:
        Enum.any?(stretches, fn {_id, s} -> s.working != [] end) or
          Enum.any?(work_items, &(&1.blocks != [])) or
          (root_row != nil and root_row.needs_you != []),
      order_id: order.id,
      selected_id: source.selected && source.selected.id,
      started_at: hd(source.events).at,
      ended_at: root_stretches.ended_at,
      now: if(root_stretches.ended_at, do: nil, else: DateTime.utc_now()),
      work_items: work_items
    }
  end

  defp needs_you(source) do
    stops = Stops.of_customer_asks(source)

    for ask <- source.asks,
        %{item_id: item_id} <- [stops[ask.id]],
        %{asked_at: from} = log when not is_nil(from) <- [source.ask_log[ask.id]],
        reduce: %{} do
      acc -> Map.update(acc, item_id, [{from, log.closed_at}], &(&1 ++ [{from, log.closed_at}]))
    end
  end

  defp work_item(item, source, needs_you) do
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
      needs_you:
        Map.get(needs_you, item.id, []) ++
          paused_stretches(source, item.id, stretches) ++
          review_stretches(source, item) ++
          pushed_back_stretches(source, item),
      asks: asks(item, source),
      send_backs: Map.get(source.send_backs, item.id, []),
      own_spend_nano: item.own_spend_nano
    }
  end

  defp pushed_back_stretches(source, item) do
    if item.id == source.order.root_item_id, do: PushedBack.stretches(source, item.id), else: []
  end

  defp review_stretches(source, item) do
    if item.id == source.order.root_item_id, do: Review.stretches(source, item.id), else: []
  end

  defp paused_stretches(source, item_id, %{working: [_ | _]}),
    do: Pause.stretches(source, item_id)

  defp paused_stretches(_source, _item_id, _stretches), do: []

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
