defmodule MataraWeb.Work.WorkOrderLive.Data.NeedsYou do
  @moduledoc false

  alias MataraWeb.Work.WorkOrderLive.Data.Pause
  alias MataraWeb.Work.WorkOrderLive.Data.PushedBack
  alias MataraWeb.Work.WorkOrderLive.Data.Stops

  def build(%{actionable?: false} = source) do
    %{
      asks: [],
      pushed_back: nil,
      delivery: nil,
      out_of_budget: nil,
      last_seq: source.events |> List.last() |> Map.fetch!(:seq)
    }
  end

  def build(source) do
    %{order: order, items: items, ask_log: ask_log, events: events} = source
    root = Enum.find(items, &(&1.id == order.root_item_id))
    titles = Map.new(items, &{&1.id, &1.title})
    stops = Stops.of_customer_asks(source)

    %{
      asks:
        (
          for_result =
            for ask <- source.open_customer_asks do
              log = Map.get(ask_log, ask.id, %{})
              stop = Map.get(stops, ask.id)
              asked_at = log[:asked_at] || ask.asked_at

              %{
                id: ask.id,
                text: ask.text,
                station: Map.get(source.station_names, ask.asking_station_id),
                asked_at: asked_at,
                age_seconds: DateTime.diff(DateTime.utc_now(), asked_at, :second),
                stopped_title: stopped_title(stop, titles),
                answer: nil
              }
            end

          sort(for_result)
        ),
      pushed_back: pushed_back(root, source),
      delivery: delivery(root, events, source),
      out_of_budget: out_of_budget(source, root),
      last_seq: events |> List.last() |> Map.fetch!(:seq)
    }
  end

  defp pushed_back(%{state: "pushed_back"} = root, source) do
    case PushedBack.open(source) do
      nil ->
        nil

      round ->
        %{
          work_item_id: root.id,
          title: root.title,
          request: source.root && source.root.request,
          station: Map.get(source.station_names, root.station_id) || round.by,
          round: round.round,
          rounds: round.rounds,
          at: round.at,
          text: round.text
        }
    end
  end

  defp pushed_back(_root, _source), do: nil

  defp out_of_budget(%{order: order} = source, %{state: "paused"} = root) do
    %{
      spent_nano: order.spent_nano,
      budget_nano: order.budget_nano,
      paused_at: Pause.paused_at(source, root.id),
      stopped:
        for item <- Pause.paused_items(source) do
          if item.id == root.id,
            do: Map.get(source.station_names, item.station_id) || item.title,
            else: item.title
        end
    }
  end

  defp out_of_budget(_source, _root), do: nil

  defp stopped_title(%{open?: true, item_id: id}, titles), do: Map.get(titles, id)
  defp stopped_title(_stop, _titles), do: nil

  def sort(cards) do
    Enum.sort_by(
      cards,
      &{if(&1.stopped_title, do: 0, else: 1), DateTime.to_unix(&1.asked_at, :microsecond)}
    )
  end

  defp delivery(%{state: "in_review"} = root, events, source) do
    returned_at =
      events
      |> Enum.filter(&(&1.kind == "returned" and &1.work_item_id == root.id))
      |> Enum.map(& &1.at)
      |> List.last()

    %{
      work_item_id: root.id,
      title: root.title,
      station: Map.get(source.station_names, root.station_id),
      attempt: root.attempt,
      returned_at: returned_at,
      result: root.result,
      attachments: attachments(root)
    }
  end

  defp delivery(_root, _events, _source), do: nil

  defp attachments(item),
    do: for(a <- item.returned_attachments, do: %{label: a["label"], sha256: a["file_sha256"]})
end
