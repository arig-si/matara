defmodule Matara.Runtime.Watch do
  @moduledoc false

  use GenServer

  import Ecto.Query

  alias Matara.Repo
  alias Matara.Runtime.RunStream
  alias Matara.Runtime.Views.CurrentRun
  alias Matara.Runtime.WorkItemRuns
  alias Matara.Work

  @batch_size 500

  def start_link(_opts), do: GenServer.start_link(__MODULE__, nil)

  @impl true
  def init(nil) do
    timeout = not_responding_after()
    Process.send_after(self(), :sweep, div(timeout, 3))
    {:ok, div(timeout, 12)}
  end

  @impl true
  def handle_info(:sweep, interval) do
    sweep(DateTime.utc_now())
    Process.send_after(self(), :sweep, interval)
    {:noreply, interval}
  end

  def sweep(now, timeout \\ not_responding_after()) do
    query = candidates(DateTime.add(now, -timeout, :millisecond))
    sweep_batch(query, nil, now, timeout)
  end

  defp not_responding_after, do: Application.fetch_env!(:matara, :runner_silent_after_ms)

  defp sweep_batch(query, after_id, now, timeout) do
    batch = if after_id, do: where(query, [current_run], current_run.id > ^after_id), else: query

    case Repo.all(batch) do
      [] ->
        :ok

      rows ->
        states = Work.work_item_states(Enum.map(rows, & &1.id))

        for row <- rows,
            state = states[row.id],
            state != nil,
            %{"value" => value} = CurrentRun.desired_state(nil, state),
            value != "stopped",
            do: watch(Map.put(row, :desired, value), now, timeout)

        sweep_batch(query, List.last(rows).id, now, timeout)
    end
  end

  defp candidates(cutoff) do
    from current_run in CurrentRun,
      where:
        is_nil(current_run.blocker) and fragment("?->>'value' = 'running'", current_run.state),
      where:
        current_run.not_responding_count > 0 or
          fragment(
            "GREATEST((?->>'since')::timestamptz, CASE WHEN ?->>'run' IS NULL OR (?->>'run')::bigint = (?->>'run')::bigint THEN (?->>'at')::timestamptz END) < ?",
            current_run.state,
            current_run.heard,
            current_run.heard,
            current_run.state,
            current_run.heard,
            ^cutoff
          ),
      order_by: current_run.id,
      limit: @batch_size,
      select: %{
        id: current_run.id,
        state: current_run.state,
        heard: current_run.heard
      }
  end

  defp watch(row, now, timeout) do
    params = %{
      run: row.state["run"],
      running_since: timestamp(row.state["since"]),
      heard_at: heard_at(row.heard, row.state["run"]),
      desired_running: row.desired == "running",
      not_responding_after_ms: timeout,
      stopped: false,
      at: now
    }

    RunStream.execute(row.id, &WorkItemRuns.watch(&1, params))
  end

  defp heard_at(%{"at" => at, "run" => run}, reported_run) when run in [nil, reported_run],
    do: timestamp(at)

  defp heard_at(_heard, _reported_run), do: nil

  defp timestamp(iso) do
    {:ok, value, _offset} = DateTime.from_iso8601(iso)
    value
  end
end
