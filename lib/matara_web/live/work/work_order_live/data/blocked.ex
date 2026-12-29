defmodule MataraWeb.Work.WorkOrderLive.Data.Blocked do
  @moduledoc false

  def stretches(source, item_id), do: Map.get(source.blocks, item_id, [])

  def blocked?(%{state: state, blocked: blocked}),
    do: state in ["in_handoff", "in_work"] and blocked

  def blocked_items(source), do: Enum.filter(source.items, &blocked?/1)
end
