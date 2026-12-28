defmodule Matara.Work.Queries.WorkItems do
  @moduledoc false

  import Ecto.Query

  alias Matara.Access.Principal
  alias Matara.Access.Scope
  alias Matara.Work.Views.WorkItem

  @texts [:request_text, :acceptance_text, :commitment_text, :result_text]
  @preloads [:attachments, :blockers | @texts]

  def preloads, do: @preloads

  def readable_by(queryable, %Scope{kind: :user}), do: queryable

  def readable_by(queryable, %Scope{kind: :worker, principal: %Principal{id: id}}),
    do: where(queryable, [item], item.id == ^id or item.parent_id == ^id)

  def readable_by(queryable, _scope), do: where(queryable, false)

  def children(parent_id), do: from(child in WorkItem, where: child.parent_id == ^parent_id)
end
