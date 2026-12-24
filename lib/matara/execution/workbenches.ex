defmodule Matara.Execution.Workbenches do
  @moduledoc false

  import Ecto.Query

  alias Matara.Access.Scope
  alias Matara.Execution.Timekeeping
  alias Matara.Execution.Workbench
  alias Matara.Extensions
  alias Matara.Repo
  alias Matara.Timesheets

  def insert(attrs), do: %Workbench{} |> Workbench.changeset(Map.new(attrs)) |> Repo.insert()

  def list, do: Repo.all(from workbench in Workbench, order_by: workbench.id)

  def fetch_for_work_item(work_item_id) do
    case Repo.one(from workbench in Workbench, where: workbench.work_item_id == ^work_item_id) do
      nil -> {:error, :not_found}
      workbench -> {:ok, workbench}
    end
  end

  def update(workbench_id, changes) do
    query = from(workbench in Workbench, where: workbench.id == ^workbench_id, select: workbench)

    case Repo.update_all(query, set: changes) do
      {1, [workbench]} -> {:ok, workbench}
      {0, []} -> :none
    end
  end

  def fetch(workbench_id) do
    case Repo.get(Workbench, workbench_id) do
      nil -> {:error, :not_found}
      workbench -> {:ok, workbench}
    end
  end

  def delete(workbench_id, connection_manager) do
    query = from(workbench in Workbench, where: workbench.id == ^workbench_id, select: workbench)

    case Repo.delete_all(query) do
      {1, [workbench]} ->
        end_turn(workbench)
        tell_destroyed(workbench, connection_manager)
        {:ok, workbench}

      {0, []} ->
        :none
    end
  end

  defp end_turn(workbench) do
    with {:ok, timesheet} <-
           Timesheets.fetch_timesheet(Scope.system(), workbench.work_item_id),
         do: Timekeeping.turn_ended(timesheet)
  end

  def setup_started?(workbench_id) do
    query =
      from workbench in Workbench,
        where: workbench.id == ^workbench_id and not is_nil(workbench.setup_started_at)

    Repo.exists?(query)
  end

  def list_for_provider(provider_id),
    do: Repo.all(from workbench in Workbench, where: workbench.provider_id == ^provider_id)

  defp tell_destroyed(workbench, connection_manager) do
    for %{identifier: identifier, events: events} <- Extensions.connected(connection_manager),
        "workbench/destroyed" in events do
      params = %{workbenchId: to_string(workbench.id)}
      Extensions.notify(identifier, "workbench/destroyed", params, connection_manager)
    end
  end

  def used do
    from(workbench in Workbench,
      group_by: [workbench.provider_id, workbench.offer],
      select: {{workbench.provider_id, workbench.offer}, count(workbench.id)}
    )
    |> Repo.all()
    |> Map.new()
  end
end
