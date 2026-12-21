defmodule Matara.Execution.Workbenches do
  @moduledoc false

  import Ecto.Query

  alias Matara.Execution.Workbench
  alias Matara.Repo

  def insert(attrs), do: %Workbench{} |> Workbench.changeset(Map.new(attrs)) |> Repo.insert()

  def list, do: Repo.all(from workbench in Workbench, order_by: workbench.id)

  def fetch_for_work_item(work_item_id) do
    case Repo.one(from workbench in Workbench, where: workbench.work_item_id == ^work_item_id) do
      nil -> {:error, :not_found}
      workbench -> {:ok, workbench}
    end
  end

  def update(workbench_id, changes),
    do:
      Repo.update_all(from(workbench in Workbench, where: workbench.id == ^workbench_id),
        set: changes
      )

  def delete(workbench_id) do
    Matara.Execution.Conversations.delete(workbench_id)
    Repo.delete_all(from(workbench in Workbench, where: workbench.id == ^workbench_id))
  end

  def list_for_provider(provider_id),
    do: Repo.all(from workbench in Workbench, where: workbench.provider_id == ^provider_id)

  def used do
    from(workbench in Workbench,
      group_by: [workbench.provider_id, workbench.offer],
      select: {{workbench.provider_id, workbench.offer}, count(workbench.id)}
    )
    |> Repo.all()
    |> Map.new()
  end
end
