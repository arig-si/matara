defmodule Matara.Work.RunnerWatch do
  @moduledoc false

  use GenServer

  import Ecto.Query

  alias Matara.Repo
  alias Matara.Work.Runner
  alias Matara.Work.RunnerStream
  alias Matara.Work.Views.WorkItem
  alias Matara.Work.Views.WorkItemRunner
  alias Matara.Work.Views.WorkItemWanted
  alias Matara.Work.WorkItemState

  @batch_size 500
  @ended_states WorkItemState.ended_strings()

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
        Enum.each(rows, &watch(&1, now, silence))
        sweep_batch(query, List.last(rows).id, now, silence)
    end
  end

  defp candidates(cutoff) do
    from runner in WorkItemRunner,
      join: item in WorkItem,
      on: item.id == runner.id,
      left_join: wanted in WorkItemWanted,
      on: wanted.id == runner.id,
      where: is_nil(runner.blocker) and fragment("?->>'value' = 'running'", runner.actual),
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
      select: %{
        id: runner.id,
        state: item.state,
        wanted: wanted.value,
        actual: runner.actual,
        heard: runner.heard
      }
  end

  defp watch(row, now, silence) do
    params = %{
      run: row.actual["run"],
      running_since: timestamp(row.actual["since"]),
      heard_at: heard_at(row.heard, row.actual["run"]),
      wanted_running: row.wanted == "running",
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
