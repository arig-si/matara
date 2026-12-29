defmodule Matara.Execution.Workbenches do
  @moduledoc false

  import Ecto.Query, except: [update: 2]

  alias Matara.Access
  alias Matara.Access.AccessToken
  alias Matara.Access.Scope
  alias Matara.Execution.Telemetry
  alias Matara.Execution.Timekeeping
  alias Matara.Execution.Workbench
  alias Matara.Execution.WorkerScope
  alias Matara.Execution.WorkItemEvents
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

  def create_token(workbench_id, work_item_id) do
    Repo.transact(fn ->
      with {:ok, token} <-
             Access.create_token(%{principal: WorkerScope.principal(work_item_id)}) do
        case update(workbench_id, access_token_id: token.id) do
          {:ok, _workbench} -> {:ok, token}
          :none -> {:error, :workbench_gone}
        end
      end
    end)
  end

  def fetch(workbench_id), do: Repo.fetch(Workbench, workbench_id)

  def delete(workbench_id, connection_manager) do
    query = from(workbench in Workbench, where: workbench.id == ^workbench_id, select: workbench)

    deleted =
      Repo.transact(fn ->
        case Repo.delete_all(query) do
          {1, [workbench]} ->
            revoke_token(workbench)
            {:ok, workbench}

          {0, []} ->
            {:error, :not_found}
        end
      end)

    case deleted do
      {:ok, workbench} ->
        end_turn(workbench)
        tell_destroyed(workbench, connection_manager)
        {:ok, workbench}

      {:error, :not_found} ->
        :none
    end
  end

  def record_destroyed(workbench_id, connection_manager, by) do
    with {:ok, workbench} <- delete(workbench_id, connection_manager) do
      Telemetry.emit(
        %{
          work_item_id: workbench.work_item_id,
          workbench_id: workbench.id,
          provider_id: workbench.provider_id
        },
        [:workbench, :destroyed],
        %{lifetime: Telemetry.since_recorded(workbench.inserted_at)},
        %{by: by}
      )

      WorkItemEvents.publish(
        workbench.work_item_id,
        {:workbench_destroyed, to_string(workbench.id)}
      )

      {:ok, workbench}
    end
  end

  defp revoke_token(%Workbench{access_token_id: nil}), do: :ok

  defp revoke_token(%Workbench{access_token_id: id}),
    do: Access.revoke_token(%AccessToken{id: id})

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
