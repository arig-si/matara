defmodule Matara.Work.RunnerWatch do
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

  The Runner decides from the row as it was read, and no lock is taken. A
  runner whose heartbeat comes in the same instant as a finding may get one
  extra Run.

  A Runner's runner is wanted running while its Work Item is in handoff or in
  work and waits on no open Ask.
  """

  use GenServer

  import Ecto.Query

  alias Matara.Repo
  alias Matara.Work.RunnerStream
  alias Matara.Work.Runner
  alias Matara.Work.WorkItemState
  alias Matara.Work.Views.{Ask, WorkItem, WorkItemRunner}

  @batch_size 500
  @ended_states WorkItemState.ended_strings()
  @running_states ~w(in_handoff in_work)

  def start_link(_opts), do: GenServer.start_link(__MODULE__, nil)

  @impl true
  def init(nil) do
    silence = silent_after()
    Process.send_after(self(), :sweep, div(silence, 3))
    {:ok, div(silence, 12)}
  end

  @impl true
  def handle_info(:sweep, interval) do
    sweep(DateTime.utc_now())
    Process.send_after(self(), :sweep, interval)
    {:noreply, interval}
  end

  def sweep(now, silence \\ silent_after()) do
    query = candidates(DateTime.add(now, -silence, :millisecond))
    sweep_batch(query, nil, now, silence)
  end

  defp silent_after, do: Application.fetch_env!(:matara, :runner_silent_after_ms)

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
      where: item.state not in @ended_states,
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

    RunnerStream.execute(row.id, &Runner.watch(&1, params))
  end

  defp heard_at(%{"at" => at, "run" => run}, actual_run) when run in [nil, actual_run],
    do: timestamp(at)

  defp heard_at(_heard, _actual_run), do: nil

  defp timestamp(iso) do
    {:ok, value, _offset} = DateTime.from_iso8601(iso)
    value
  end
end
