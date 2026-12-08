defmodule MataraWeb.WorkOrderPage.Slice.NeedsYou do
  @moduledoc false

  alias MataraWeb.WorkOrderPage.Slice.Stops

  def build(source) do
    %{order: order, items: items, ask_log: ask_log, events: events} = source
    root = Enum.find(items, &(&1.id == order.root_item_id))
    titles = Map.new(items, &{&1.id, &1.title})
    stops = Stops.of_customer_asks(source)

    %{
      asks:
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
        |> sort(),
      delivery: delivery(root, events),
      last_seq: events |> List.last() |> Map.fetch!(:seq)
    }
  end

  defp stopped_title(%{open?: true, item_id: id}, titles), do: Map.get(titles, id)
  defp stopped_title(_stop, _titles), do: nil

  def sort(cards) do
    Enum.sort_by(
      cards,
      &{if(&1.stopped_title, do: 0, else: 1), DateTime.to_unix(&1.asked_at, :microsecond)}
    )
  end

  defp delivery(%{state: "in_review"} = root, events) do
    returned_at =
      events
      |> Enum.filter(&(&1.kind == "returned" and &1.work_item_id == root.id))
      |> Enum.map(& &1.at)
      |> List.last()

    %{
      work_item_id: root.id,
      title: root.title,
      returned_at: returned_at,
      result: root.result,
      attachments: attachments(root)
    }
  end

  defp delivery(_root, _events), do: nil

  defp attachments(item),
    do: for(a <- item.returned_attachments, do: %{label: a["label"], sha256: a["file_sha256"]})
end
