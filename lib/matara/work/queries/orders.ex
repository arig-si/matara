defmodule Matara.Work.Queries.Orders do
  import Ecto.Query

  alias Matara.Repo
  alias Matara.Revisions.Revision
  alias Matara.Work.{Item, Order}

  def order_roots(query) do
    from o in query,
      as: :order,
      join: i in Item,
      as: :root,
      on: i.id == o.root_item_id,
      join: r in Revision,
      on: r.id == o.revision_id
  end

  def floor_has_orders?(floor_id) do
    Repo.exists?(
      from order in Order,
        join: revision in Revision,
        on: order.revision_id == revision.id,
        where: revision.floor_id == ^floor_id
    )
  end

  def order_detail(query, id) do
    query
    |> where([order], order.id == ^id)
    |> with_root()
    |> select_merge([_order, root], %{request: root.request, acceptance: root.acceptance})
  end

  def with_root(query) do
    from [o, i, r] in order_roots(query),
      select: %{
        id: o.id,
        revision_id: o.revision_id,
        floor_id: r.floor_id,
        root_item_id: i.id,
        title: i.title,
        created_at: type(fragment("uuid_extract_timestamp(?)", o.id), :utc_datetime_usec),
        submitted_by: %{kind: "person", id: o.submitted_by_user_id},
        customer_id: o.customer_id,
        due_on: o.due_on,
        state: i.state,
        held_kind: i.held_kind,
        budget_nano: i.budget_nano,
        spent_nano: i.spent_nano
      }
  end

  def project_order(id), do: Repo.one(with_root(from o in Order, where: o.id == ^id))
end
