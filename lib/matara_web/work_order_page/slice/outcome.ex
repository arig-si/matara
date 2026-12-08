defmodule MataraWeb.WorkOrderPage.Slice.Outcome do
  @moduledoc false

  alias MataraWeb.WorkOrderPage.Slice.{Attachment, Stage}

  def build(%{order: order, floor: floor, items: items, events: events} = source) do
    root = Enum.find(items, &(&1.id == order.root_item_id))

    case {Stage.of(source), root.state} do
      {:submitted, _} ->
        %{status: :none, result: nil, attachments: [], cancel_reason: nil}

      {_, "accepted"} ->
        %{
          status: :accepted,
          result: root.result,
          attachments: for(a <- root.returned_attachments, do: Attachment.link(a, floor)),
          cancel_reason: nil
        }

      {_, "cancelled"} ->
        %{
          status: :cancelled,
          result: nil,
          attachments: [],
          cancel_reason: cancel_reason(events, root.id)
        }

      _ ->
        %{status: :none, result: nil, attachments: [], cancel_reason: nil}
    end
  end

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
