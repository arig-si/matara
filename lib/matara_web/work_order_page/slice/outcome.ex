defmodule MataraWeb.WorkOrderPage.Slice.Outcome do
  @moduledoc false

  def build(%{order: order, floor: floor, items: items, events: events}) do
    root = Enum.find(items, &(&1.id == order.root_item_id))

    case root.state do
      "accepted" ->
        %{
          status: :accepted,
          result: root.result,
          attachments:
            for(a <- root.returned_attachments, do: attachment(a, floor)),
          cancel_reason: nil
        }

      "cancelled" ->
        %{
          status: :cancelled,
          result: nil,
          attachments: [],
          cancel_reason: cancel_reason(events, root.id)
        }

      _ ->
        %{status: :open, result: nil, attachments: [], cancel_reason: nil}
    end
  end

  defp attachment(%{"url" => url} = a, _floor) when is_binary(url),
    do: %{label: a["label"], href: url}

  defp attachment(%{"file_sha256" => sha} = a, floor),
    do: %{label: a["label"], href: "/floors/#{floor.id}/files/#{sha}"}

  defp cancel_reason(events, root_id) do
    events
    |> Enum.filter(&(&1.kind == "cancelled" and &1.work_item_id == root_id))
    |> List.last()
    |> case do
      nil -> nil
      event -> event.detail["reason"]
    end
  end
end
