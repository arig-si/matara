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
end
