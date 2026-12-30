defmodule MataraWeb.Work.WorkOrderLive.Data.Outcome do
  @moduledoc false

  alias MataraWeb.Work.WorkOrderLive.Data.Attachment
  alias MataraWeb.Work.WorkOrderLive.Data.Stage

  def build(%{order: order, floor: floor, items: items, events: events} = source) do
    root = Enum.find(items, &(&1.id == order.root_item_id))
    deliveries = source.deliveries

    base = %{
      status: :none,
      result: nil,
      attachments: [],
      files: [],
      cancel_reason: nil,
      attempt: nil,
      delivered_at: nil,
      decided_at: nil,
      rejected: rejected(deliveries)
    }

    case {Stage.of(source), root.state} do
      {:submitted, _} ->
        base

      {_, state} when state in ["accepted", "in_review"] ->
        current = List.last(deliveries)

        Map.merge(base, %{
          status: if(state == "accepted", do: :accepted, else: :delivered),
          result: root.result,
          attachments: for(a <- root.returned_attachments, do: Attachment.link(a, floor)),
          files: source.files,
          attempt: current && current.attempt,
          delivered_at: current && current.at,
          decided_at: current && current.decision && current.decision.at
        })

      {_, "cancelled"} ->
        %{base | status: :cancelled, cancel_reason: cancel_reason(events, root.id)}

      _ ->
        base
    end
  end

  defp rejected(deliveries) do
    for %{decision: %{kind: :rejected}} = delivery <- deliveries, do: delivery
  end

  defp cancel_reason(events, root_id) do
    events
    |> Enum.filter(&(&1.kind == "cancelled" and &1.work_item_id == root_id))
    |> List.last()
    |> case do
      nil -> nil
      event -> event.reason
    end
  end
end
