defmodule MataraWeb.Work.WorkOrderLive.Data.Stage do
  @moduledoc false

  def of(%{order: order, items: items, events: events}) do
    root = Enum.find(items, &(&1.id == order.root_item_id))

    committed? =
      Enum.any?(events, &(&1.kind == "committed" and &1.work_item_id == order.root_item_id))

    if root.state == "in_handoff" and not committed?, do: :submitted, else: :started
  end
end
