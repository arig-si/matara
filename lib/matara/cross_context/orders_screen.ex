defmodule Matara.CrossContext.OrdersScreen do
  import Ecto.Query

  alias Matara.{Repo, Work}
  alias Matara.Access.Scope
  alias Matara.Floors.Floor
  alias Matara.History.Event
  alias Matara.Work.{Access, Approvals, Ask}

  def list_screen_orders(%Scope{kind: :person} = scope, limit) do
    {rows, rest} =
      scope
      |> orders_screen_query()
      |> limit(^(limit + 1))
      |> Repo.all()
      |> Enum.split(limit)

    {:ok, %{data: rows, more?: rest != []}}
  end

  defp orders_screen_query(scope) do
    terminal = ~w(accepted cancelled)
    awaiting_customer = ~w(in_review pushed_back)
    member? = Scope.member?(scope)

    transition =
      from e in Event,
        where: e.item_id == parent_as(:root).id and not is_nil(e.to_state),
        where: is_nil(e.from_state) or e.from_state != e.to_state,
        order_by: [desc: e.seq],
        limit: 1,
        select: %{at: e.at, state: e.to_state}

    rows =
      from [order, root, revision] in Work.order_roots(Access.orders(scope)),
        join: floor in Floor,
        on: floor.id == revision.floor_id,
        left_lateral_join: transition in subquery(transition),
        on: root.state in ^(terminal ++ awaiting_customer) and transition.state == root.state,
        left_join: asks in subquery(Ask.addressed_open_by_order(scope)),
        on: asks.order_id == order.id,
        left_join: approvals in subquery(Approvals.waiting_by_order(scope)),
        on: approvals.order_id == order.id,
        select: %{
          id: order.id,
          title: root.title,
          state: root.state,
          spent_nano: root.spent_nano,
          budget_nano: root.budget_nano,
          created_at: type(fragment("uuid_extract_timestamp(?)", order.id), :utc_datetime_usec),
          floor_name: floor.name,
          held_kind: root.held_kind,
          ask_count: coalesce(asks.count, 0),
          approval_count: coalesce(approvals.count, 0),
          ended_at:
            type(
              fragment(
                "CASE WHEN ? IN (?) THEN ? END",
                root.state,
                splice(^terminal),
                transition.at
              ),
              :utc_datetime_usec
            ),
          section:
            fragment(
              "CASE WHEN ? IN (?) THEN 2 WHEN ? OR ? IS NOT NULL OR ? IS NOT NULL THEN 0 ELSE 1 END",
              root.state,
              splice(^terminal),
              ^member? and root.state in ^awaiting_customer and
                coalesce(order.customer_id, order.submitted_by_user_id) ==
                  type(^scope.subject_id, :binary_id),
              asks.count,
              approvals.count
            ),
          attention_at:
            fragment(
              "LEAST(?, ?, CASE WHEN ? THEN ? END)",
              asks.oldest_at,
              approvals.oldest_at,
              ^member? and root.state in ^awaiting_customer and
                coalesce(order.customer_id, order.submitted_by_user_id) ==
                  type(^scope.subject_id, :binary_id),
              transition.at
            )
        }

    from row in subquery(rows),
      order_by: [
        asc: row.section,
        asc_nulls_last: fragment("CASE WHEN ? = 0 THEN ? END", row.section, row.attention_at),
        desc_nulls_last:
          fragment("CASE WHEN ? = 1 THEN ? ELSE ? END", row.section, row.created_at, row.ended_at),
        asc: row.id
      ]
  end
end
