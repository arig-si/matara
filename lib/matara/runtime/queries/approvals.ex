defmodule Matara.Runtime.Queries.Approvals do
  @moduledoc false

  import Ecto.Query

  alias Matara.Runtime.ApprovalRequest

  def waiting(query \\ ApprovalRequest), do: where(query, [request], request.state == "waiting")

  def waiting_by_work_order(answerable) do
    from request in waiting(answerable),
      group_by: request.work_order_id,
      select: %{
        work_order_id: request.work_order_id,
        count: count()
      }
  end

  def waiting_for_work_order(work_order_id),
    do: where(waiting(), [r], r.work_order_id == ^work_order_id)

  def waiting_work_item_ids(work_item_ids) do
    from request in waiting(),
      where: request.work_item_id in ^work_item_ids,
      distinct: true,
      select: request.work_item_id
  end
end
