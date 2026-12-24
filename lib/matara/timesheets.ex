defmodule Matara.Timesheets do
  @moduledoc "Keeps when the agent of each Work Item worked and when it waited for a Workbench."

  import Ecto.Query, only: [from: 2, lock: 2]

  alias Matara.Repo
  alias Matara.Timesheets.Policy
  alias Matara.Timesheets.Timesheet

  def turn_started(scope, work_item_id, at),
    do: write(scope, work_item_id, &Timesheet.start_line(&1, %{kind: :turn, started_at: at}))

  def turn_ended(scope, work_item_id, at),
    do: write(scope, work_item_id, &Timesheet.end_line(&1, :turn, at))

  def workbench_wait_started(scope, work_item_id, reason, at) do
    attrs = %{kind: :workbench_wait, reason: reason, started_at: at}
    write(scope, work_item_id, &Timesheet.start_line(&1, attrs))
  end

  def workbench_wait_ended(scope, work_item_id, at),
    do: write(scope, work_item_id, &Timesheet.end_line(&1, :workbench_wait, at))

  def list_timesheets(scope, work_item_ids) do
    with :ok <- Bodyguard.permit(Policy, :read, scope) do
      kept =
        from(timesheet in Timesheet, where: timesheet.work_item_id in ^work_item_ids)
        |> Repo.all()
        |> Repo.preload(:lines)
        |> Map.new(&{to_string(&1.work_item_id), &1})

      {:ok, Enum.map(work_item_ids, &Map.get_lazy(kept, to_string(&1), fn -> empty(&1) end))}
    end
  end

  def subscribe_timesheets(scope, work_item_ids) do
    with :ok <- Bodyguard.permit(Policy, :read, scope),
         do: Enum.each(work_item_ids, &Phoenix.PubSub.subscribe(Matara.PubSub, topic(&1)))
  end

  defp write(scope, work_item_id, change) do
    with :ok <- Bodyguard.permit(Policy, :write, scope),
         {:ok, _timesheet} <- Repo.transact(fn -> save(work_item_id, change) end),
         do: :ok
  end

  defp save(work_item_id, change) do
    with {:ok, timesheet} <- fetch_locked(work_item_id), do: update_timesheet(change.(timesheet))
  end

  defp fetch_locked(work_item_id) do
    new = Timesheet.changeset(%Timesheet{}, %{work_item_id: work_item_id})

    with {:ok, _timesheet} <- Repo.insert(new, on_conflict: :nothing) do
      timesheet = Repo.get!(lock(Timesheet, "FOR UPDATE"), work_item_id)
      {:ok, Repo.preload(timesheet, :lines)}
    end
  end

  defp update_timesheet(%Ecto.Changeset{changes: changes, data: timesheet}) when changes == %{},
    do: {:ok, timesheet}

  defp update_timesheet(changeset) do
    with {:ok, timesheet} <- Repo.update(changeset) do
      timesheet = Repo.preload(timesheet, :lines, force: true)
      broadcast_timesheet({:updated, timesheet})
      {:ok, timesheet}
    end
  end

  defp empty(work_item_id) do
    %Timesheet{lines: []}
    |> Timesheet.changeset(%{work_item_id: work_item_id})
    |> Ecto.Changeset.apply_changes()
  end

  defp broadcast_timesheet({_action, timesheet} = message),
    do: Phoenix.PubSub.broadcast(Matara.PubSub, topic(timesheet.work_item_id), message)

  defp topic(work_item_id), do: "timesheet:#{work_item_id}"
end
