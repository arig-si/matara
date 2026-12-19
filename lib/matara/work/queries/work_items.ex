defmodule Matara.Work.Queries.WorkItems do
  @moduledoc false

  import Ecto.Query

  alias Matara.Access.Principal
  alias Matara.Access.Scope
  alias Matara.Work.Views.Blocker
  alias Matara.Work.Views.WorkItem

  @texts [:request_text, :acceptance_text, :commitment_text, :result_text]
  @preloads [:attachments, :blockers | @texts]

  def preloads, do: @preloads

  def readable_by(queryable, %Scope{kind: :user}), do: queryable

  def readable_by(queryable, %Scope{kind: :runner, principal: %Principal{id: id} = principal}) do
    {:ok, worker} = Principal.dump(principal)
    where(queryable, [item], item.worker == ^worker or item.parent_id == ^id)
  end

  def readable_by(queryable, _scope), do: where(queryable, false)

  def children(parent_id), do: from(child in WorkItem, where: child.parent_id == ^parent_id)

  def troubled(work_order_id, other_troubled_ids) do
    blocked = from(blocker in Blocker.open(), select: blocker.work_item_id)

    from item in WorkItem,
      where: item.work_order_id == ^work_order_id and is_nil(item.ended_at),
      where: item.id in subquery(blocked) or item.id in subquery(other_troubled_ids),
      select: %{
        id: item.id,
        station_id: item.station_id,
        title: item.title,
        state: item.state,
        item: item
      }
  end

  def no_other_troubled_ids, do: from(item in WorkItem, where: false, select: item.id)
end
