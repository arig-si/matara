defmodule Matara.Work.Worker do
  @moduledoc false

  import Ecto.Query

  alias Matara.Access.Principal
  alias Matara.Access.Scope
  alias Matara.Repo
  alias Matara.Work.Views.WorkItem

  def principal(%Scope{principal: %Principal{} = principal}) do
    {:ok, worker} = Principal.dump(principal)
    worker
  end

  def principal(_scope), do: nil

  def worker?(%{worker: worker}, scope) when is_binary(worker), do: worker == principal(scope)
  def worker?(_item, _scope), do: false

  def worker_of?(nil, _scope), do: false

  def worker_of?(work_item_id, scope),
    do: Repo.exists?(where(work_items(scope), [item], item.id == ^work_item_id))

  def works_in?(work_order_id, scope),
    do: Repo.exists?(where(work_items(scope), [item], item.work_order_id == ^work_order_id))

  def work_items(scope) do
    case principal(scope) do
      nil -> from(item in WorkItem, where: false)
      worker -> from(item in WorkItem, where: item.worker == ^worker)
    end
  end

  def work_item_ids(scope), do: select(work_items(scope), [item], item.id)
end
