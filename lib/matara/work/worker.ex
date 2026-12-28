defmodule Matara.Work.Worker do
  @moduledoc false

  import Ecto.Query

  alias Matara.Access.Principal
  alias Matara.Access.Scope
  alias Matara.Work.Policy
  alias Matara.Work.Views.WorkItem

  defdelegate principal(scope), to: Policy

  def work_items(%Scope{principal: %Principal{kind: "worker", id: id}}),
    do: from(item in WorkItem, where: item.id == ^id)

  def work_items(_scope), do: from(item in WorkItem, where: false)

  def work_item_ids(scope), do: select(work_items(scope), [item], item.id)
end
