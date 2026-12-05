defmodule Matara.Work.Queries.ApprovalRequests do
  import Ecto.Query
  import Matara.Work.ApprovalRequest, only: [waiting: 0]

  alias Matara.Repo
  alias Matara.Work.{Item, Order}

  def approvals_waiting_by_order(%{kind: :person} = scope) do
    from [request, item] in answerable_by(waiting(), scope),
      group_by: item.order_id,
      select: %{
        order_id: item.order_id,
        count: count(),
        oldest_at: type(min(request.raised_at), :utc_datetime_usec)
      }
  end

  def approval_waiting_item_ids(item_ids) do
    from(request in waiting(),
      where: request.item_id in ^item_ids,
      distinct: true,
      select: request.item_id
    )
    |> Repo.all()
    |> MapSet.new()
  end

  def order_approval_waiting?(order_id) do
    from(request in waiting(),
      join: item in Item,
      on: item.id == request.item_id,
      where: item.order_id == ^order_id
    )
    |> Repo.exists?()
  end

  def answerable_by(query, scope) do
    query =
      from request in query,
        join: item in Item,
        on: item.id == request.item_id,
        join: order in Order,
        on: order.id == item.order_id

    if scope.role == :owner do
      query
    else
      where(
        query,
        [_, _, order],
        coalesce(order.customer_id, order.submitted_by_user_id) ==
          type(^scope.subject_id, :binary_id)
      )
    end
  end
end
