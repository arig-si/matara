defmodule Matara.Work.Evented.RunnerWatch do
  @moduledoc """
  Finds the runners that have been silent for too long and tells their
  Runner, without a request from outside. It runs every twelfth of the
  silence the configuration allows, `runner_silent_after_ms`, first after a
  third of it.

  `sweep/1` looks at the rows of `Matara.Work.Views.WorkItemRunner` whose
  runtime reports a running Run, whose Runner is not held and whose Work Item
  is not accepted or cancelled. For each one silent longer than the allowed
  silence, or found not responding before, it runs `Matara.Work.Runner.watch/2`
  with what the row says.

  A row may change between the read and the Runner's decision. The decision
  that a runner is not responding commits only if the row still has the
  heartbeat and the running report it was decided from, so a heartbeat heard
  in between cancels it. That update and a heartbeat's update of the row are
  ordered by Postgres, and no lock is taken.

  A Runner's runner is wanted running while its Work Item is in handoff or in
  work and waits on no open Ask, as in `Matara.Work.Wanted`.
  """

  use GenServer

  import Ecto.Query

  alias Ecto.Multi
  alias Matara.Repo
  alias Matara.Work.Evented.RunnerStream
  alias Matara.Work.Events.RunnerNotResponding
  alias Matara.Work.Queries.Heartbeats
  alias Matara.Work.Runner
  alias Matara.Work.Views.{Ask, WorkItem, WorkItemRunner}

  @batch_size 500
  @final_states ~w(accepted cancelled)
  @running_states ~w(in_handoff in_work)

  def start_link(_opts), do: GenServer.start_link(__MODULE__, nil)

  @impl true
  def init(nil) do
    silence = Heartbeats.runner_silent_after()
    Process.send_after(self(), :sweep, div(silence, 3))
    {:ok, div(silence, 12)}
  end

  @impl true
  def handle_info(:sweep, interval) do
    sweep(DateTime.utc_now())
    Process.send_after(self(), :sweep, interval)
    {:noreply, interval}
  end

  def sweep(now, silence \\ Heartbeats.runner_silent_after()) do
    query = candidates(DateTime.add(now, -silence, :millisecond))
    sweep_batch(query, nil, now, silence)
  end

  defp sweep_batch(query, after_id, now, silence) do
    batch = if after_id, do: where(query, [runner], runner.id > ^after_id), else: query

    case Repo.all(batch) do
      [] ->
        :ok

      rows ->
        waiting = waiting_on_ask(Enum.map(rows, & &1.id))
        Enum.each(rows, &watch(&1, MapSet.member?(waiting, &1.id), now, silence))
        sweep_batch(query, List.last(rows).id, now, silence)
    end
  end

  defp candidates(cutoff) do
    from runner in WorkItemRunner,
      join: item in WorkItem,
      on: item.id == runner.id,
      where: is_nil(runner.held) and fragment("?->>'value' = 'running'", runner.actual),
      where: item.state not in @final_states,
      where:
        runner.silences > 0 or
          fragment(
            "GREATEST((?->>'since')::timestamptz, CASE WHEN ?->>'run' IS NULL OR (?->>'run')::bigint = (?->>'run')::bigint THEN (?->>'at')::timestamptz END) < ?",
            runner.actual,
            runner.heard,
            runner.heard,
            runner.actual,
            runner.heard,
            ^cutoff
          ),
      order_by: runner.id,
      limit: @batch_size,
      select: %{id: runner.id, state: item.state, actual: runner.actual, heard: runner.heard}
  end

  defp waiting_on_ask(ids) do
    Repo.all(
      from ask in Ask,
        where: ask.asking_work_item_id in ^ids and ask.state == :open and ask.wait,
        distinct: true,
        select: ask.asking_work_item_id
    )
    |> MapSet.new()
  end

  defp watch(row, waiting?, now, silence) do
    params = %{
      run: row.actual["run"],
      running_since: timestamp(row.actual["since"]),
      heard_at: heard_at(row.heard, row.actual["run"]),
      wanted_running: row.state in @running_states and not waiting?,
      silent_after_ms: silence,
      work_item_state: row.state,
      at: now
    }

    RunnerStream.execute(row.id, &Runner.watch(&1, params), [&still_silent(&1, &2, row)])
  end

  defp still_silent(multi, %RunnerNotResponding{} = event, row) do
    Multi.run(multi, {__MODULE__, :still_silent}, fn repo, _changes ->
      unchanged =
        from runner in WorkItemRunner,
          where: runner.id == ^row.id,
          where: fragment("?->>'since' = ?", runner.actual, ^row.actual["since"]),
          where: fragment("(?->>'run')::bigint = ?", runner.actual, ^row.actual["run"]),
          where: fragment("?->>'at' IS NOT DISTINCT FROM ?", runner.heard, ^heard_text(row.heard))

      case repo.update_all(unchanged, set: [silences: event.silences]) do
        {1, _} -> {:ok, row.id}
        {0, _} -> {:error, :heard}
      end
    end)
  end

  defp still_silent(multi, _event, _row), do: multi

  defp heard_at(%{"at" => at, "run" => run}, actual_run) when run in [nil, actual_run],
    do: timestamp(at)

  defp heard_at(_heard, _actual_run), do: nil

  defp heard_text(%{"at" => at}), do: at
  defp heard_text(_heard), do: nil

  defp timestamp(iso) do
    {:ok, value, _offset} = DateTime.from_iso8601(iso)
    value
  end
end
