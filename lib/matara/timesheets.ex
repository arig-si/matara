defmodule Matara.Timesheets do
  @moduledoc "Keeps when the agent of each Work Item worked and when it waited for a Workbench."

  import Ecto.Query

  alias Matara.Repo
  alias Matara.Timesheets.Policy
  alias Matara.Timesheets.Timesheet
  alias Matara.Timesheets.Turn
  alias Matara.Timesheets.WorkbenchWait

  def turn_started(scope, work_item_id, at) do
    with :ok <- Bodyguard.permit(Policy, :write, scope),
         do: start_line(Turn, %{work_item_id: work_item_id, started_at: at})
  end

  def turn_ended(scope, work_item_id, at) do
    with :ok <- Bodyguard.permit(Policy, :write, scope), do: end_line(Turn, work_item_id, at)
  end

  def workbench_wait_started(scope, work_item_id, reason, at) do
    with :ok <- Bodyguard.permit(Policy, :write, scope) do
      if waiting_for?(work_item_id, reason),
        do: :ok,
        else:
          start_line(WorkbenchWait, %{work_item_id: work_item_id, reason: reason, started_at: at})
    end
  end

  def workbench_wait_ended(scope, work_item_id, at) do
    with :ok <- Bodyguard.permit(Policy, :write, scope),
         do: end_line(WorkbenchWait, work_item_id, at)
  end

  def list_timesheets(scope, work_item_ids) do
    with :ok <- Bodyguard.permit(Policy, :read, scope) do
      turns = lines(Turn, work_item_ids, [:started_at, :ended_at])
      waits = lines(WorkbenchWait, work_item_ids, [:started_at, :ended_at, :reason])

      {:ok,
       for id <- Enum.map(work_item_ids, &to_string/1) do
         %Timesheet{
           work_item_id: id,
           turns: Map.get(turns, id, []),
           workbench_waits: Map.get(waits, id, [])
         }
       end}
    end
  end

  def subscribe(scope, work_item_ids) do
    with :ok <- Bodyguard.permit(Policy, :read, scope),
         do: Enum.each(work_item_ids, &Phoenix.PubSub.subscribe(Matara.PubSub, topic(&1)))
  end

  defp start_line(schema, attrs) do
    changeset = schema.changeset(struct(schema), attrs)

    result =
      Repo.transact(fn ->
        end_open(schema, attrs.work_item_id, attrs.started_at)
        Repo.insert(changeset)
      end)

    with {:ok, _line} <- result, do: notify(attrs.work_item_id)
  end

  defp end_line(schema, work_item_id, at) do
    case end_open(schema, work_item_id, at) do
      0 -> :ok
      _ended -> notify(work_item_id)
    end
  end

  defp end_open(schema, work_item_id, at) do
    {ended, _} = schema |> open(work_item_id) |> Repo.update_all(set: [ended_at: at])
    ended
  end

  defp waiting_for?(work_item_id, reason),
    do: WorkbenchWait |> open(work_item_id) |> where(reason: ^reason) |> Repo.exists?()

  defp open(schema, work_item_id),
    do: from(line in schema, where: line.work_item_id == ^work_item_id and is_nil(line.ended_at))

  defp lines(schema, work_item_ids, fields) do
    query =
      from line in schema, where: line.work_item_id in ^work_item_ids, order_by: line.started_at

    query
    |> Repo.all()
    |> Enum.group_by(&to_string(&1.work_item_id), &Map.take(&1, fields))
  end

  defp notify(work_item_id) do
    work_item_id = to_string(work_item_id)

    Phoenix.PubSub.broadcast(
      Matara.PubSub,
      topic(work_item_id),
      {:timesheet_changed, work_item_id}
    )
  end

  defp topic(work_item_id), do: "timesheet:#{work_item_id}"
end
