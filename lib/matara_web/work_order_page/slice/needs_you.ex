defmodule MataraWeb.WorkOrderPage.Slice.NeedsYou do
  @moduledoc false

  def build(source) do
    %{order: order, items: items, ask_log: ask_log, events: events} = source
    root = Enum.find(items, &(&1.id == order.root_item_id))
    titles = Map.new(items, &{&1.id, &1.title})

    %{
      asks:
        for ask <- source.open_customer_asks do
          log = Map.get(ask_log, ask.id, %{})

          %{
            id: ask.id,
            work_item_id: ask.item_id,
            work_item_title: titles[ask.item_id],
            asked_by: log[:asked_by],
            asked_at: log[:asked_at],
            text: ask.text
          }
        end,
      delivery: delivery(root, events)
    }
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
