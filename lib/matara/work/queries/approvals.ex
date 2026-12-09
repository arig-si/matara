defmodule Matara.Work.Queries.Approvals do
  @moduledoc """
  Queries of the ApprovalRequests of Work Items.

  A person reads, lists, answers and counts the ApprovalRequests of the Work
  Orders they are the customer of, or submitted when they have no customer; an
  owner does so for every Work Order. No runner or runtime does.
  """

  import Ecto.Query

  alias Matara.Access.Scope
  alias Matara.Repo
  alias Matara.Work.ApprovalRequest
  alias Matara.Work.Views.WorkOrder

  def answerable(%Scope{kind: :person, role: :owner}), do: ApprovalRequest

  def answerable(%Scope{kind: :person, subject_id: user_id}) do
    from request in ApprovalRequest,
      join: work_order in WorkOrder,
      on: work_order.id == request.work_order_id,
      where:
        coalesce(work_order.customer_id, work_order.submitted_by_user_id) ==
          type(^user_id, Ecto.UUID)
  end

  def answerable(_scope), do: from(request in ApprovalRequest, where: false)

  def waiting(query \\ ApprovalRequest),
    do: where(query, [request], request.state == "waiting")

  def waiting_by_work_order(scope) do
    from request in waiting(answerable(scope)),
      group_by: request.work_order_id,
      select: %{
        work_order_id: request.work_order_id,
        count: count(),
        oldest_at: min(request.raised_at)
      }
  end

  def work_order_approval_waiting?(work_order_id),
    do: Repo.exists?(where(waiting(), [r], r.work_order_id == ^work_order_id))

  def approval_waiting_work_item_ids(work_item_ids) do
    from(request in waiting(),
      where: request.work_item_id in ^work_item_ids,
      distinct: true,
      select: request.work_item_id
    )
    |> Repo.all()
    |> MapSet.new()
  end
end
