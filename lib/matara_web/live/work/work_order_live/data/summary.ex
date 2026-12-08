defmodule MataraWeb.Work.WorkOrderLive.Data.Summary do
  @moduledoc false

  alias MataraWeb.Work.WorkOrderLive.Data.{
    Hold,
    Pause,
    Progress,
    PushedBack,
    Review,
    Stage,
    Stops
  }

  def build(source) do
    %{order: order, floor: floor, events: events, stretches: stretches} = source
    root = Enum.find(source.items, &(&1.id == order.root_item_id))
    root_stretches = Map.fetch!(stretches, order.root_item_id)
    started_at = hd(events).at
    committed_at = committed_at(events, order.root_item_id) || started_at
    now = DateTime.utc_now()
    paused_at = Pause.paused_at(source, order.root_item_id)
    finish = root_stretches.ended_at || now

    review_at = Review.since(source, order.root_item_id)
    pushed_back_at = PushedBack.since(source, order.root_item_id)

    review_seconds =
      source
      |> Review.stretches(order.root_item_id)
      |> Enum.map(fn {from, to} -> seconds(from, to || now) end)
      |> Enum.sum()

    paused_seconds =
      source
      |> Pause.stretches(order.root_item_id)
      |> Enum.map(fn {from, to} -> seconds(from, to || now) end)
      |> Enum.sum()

    %{
      root_item_id: order.root_item_id,
      title: order.title,
      stage: Stage.of(source),
      progress: Progress.build(source),
      state: order.state,
      root_station: Map.get(source.station_names, root.station_id),
      started_at: started_at,
      committed_at: committed_at,
      ended_at: root_stretches.ended_at,
      held_count: length(Hold.held_items(source)),
      paused_at: paused_at,
      paused_seconds: paused_seconds,
      review_waiting_seconds: review_at && seconds(review_at, now),
      pushed_back_waiting_seconds: pushed_back_at && seconds(pushed_back_at, now),
      in_work_seconds: max(seconds(committed_at, finish) - paused_seconds - review_seconds, 0),
      elapsed_seconds: seconds(started_at, finish),
      agents_worked_seconds:
        stretches
        |> Map.values()
        |> Enum.flat_map(& &1.working)
        |> Enum.map(&seconds(&1.from, &1.to || finish))
        |> Enum.sum(),
      waiting_for_customer_seconds: waiting_seconds(source, root_stretches, finish),
      spent_nano: order.spent_nano,
      budget_nano: order.budget_nano,
      floor_id: floor.id,
      floor_name: floor.name
    }
  end

  defp committed_at(events, root_id) do
    case Enum.find(events, &(&1.kind == "committed" and &1.work_item_id == root_id)) do
      nil -> nil
      event -> event.at
    end
  end

  defp waiting_seconds(source, root_stretches, finish) do
    review_and_pause =
      for %{state: state} = stretch <- root_stretches.states,
          state in ["in_review", "paused", "pushed_back"] do
        {stretch.from, stretch.to || finish}
      end

    stops = Stops.of_customer_asks(source)

    open_asks =
      for ask <- source.asks,
          stops[ask.id],
          %{asked_at: from} = log when not is_nil(from) <- [source.ask_log[ask.id]] do
        {from, log.closed_at || finish}
      end

    (review_and_pause ++ open_asks)
    |> Enum.sort_by(&elem(&1, 0), DateTime)
    |> Enum.reduce([], fn
      {from, to}, [{prev_from, prev_to} | rest] ->
        if DateTime.compare(from, prev_to) == :gt,
          do: [{from, to}, {prev_from, prev_to} | rest],
          else: [{prev_from, Enum.max([prev_to, to], DateTime)} | rest]

      interval, [] ->
        [interval]
    end)
    |> Enum.map(fn {from, to} -> seconds(from, to) end)
    |> Enum.sum()
  end

  defp seconds(from, to), do: DateTime.diff(to, from, :second)
end
