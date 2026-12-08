defmodule Matara.Work.Evented.Runners do
  @moduledoc """
  Keeps what runners report about their Work Items in `work_item_runners`, one
  row per Work Item. A report reads the row, computes what to store from it,
  and writes it in one statement that inserts the row or updates it. That
  statement refuses a report of a Run earlier than the row's `run`. No lock is
  taken: two reports at the same instant may both compute from the same row,
  and the later write wins. It appends no event.

  After a heartbeat changes, it tells the subscribers of the Work Order's topic
  `{:work_order_heartbeats, work_order_id}`.
  """

  import Ecto.Query

  alias Matara.Repo
  alias Matara.Work.Views.{WorkItem, WorkItemRunner, WorkOrder}

  @final_states ~w(accepted cancelled)

  def topic(work_order_id), do: "work_order_heartbeats:#{work_order_id}"

  def get(item),
    do:
      Repo.get(WorkItemRunner, item.id) ||
        %WorkItemRunner{id: item.id, work_order_id: item.work_order_id}

  def report_heartbeat(%{state: state} = item, _run) when state in @final_states,
    do: {:ok, get(item)}

  def report_heartbeat(item, run) do
    with {:ok, runner} <- write(item, [heard: heard(run, now()), direct_heartbeat: true], run) do
      notify(item.work_order_id)
      {:ok, runner}
    end
  end

  def report_heartbeats(floor_id, beats) do
    ids = Map.keys(beats)

    runs =
      Repo.all(
        from runner in WorkItemRunner,
          where: runner.id in ^ids,
          select: {type(runner.id, Ecto.UUID), runner.run}
      )
      |> Map.new()

    at = now()

    rows =
      for {id, reported} <- beats,
          {:ok, run} <- [accepted_run(reported, Map.get(runs, id, 0))],
          do: %{id: id, heard: heard(run, at)}

    store_heartbeats(floor_id, rows)
  end

  def park(%{state: state} = item) when state in @final_states, do: {:ok, get(item)}

  def park(item) do
    runner = get(item)
    write(item, [parked: parked(runner.parked, runner.run, now())], nil)
  end

  def clear_parked(%{state: "paused"} = item), do: {:ok, get(item)}

  def clear_parked(item) do
    Repo.update_all(
      from(runner in WorkItemRunner, where: runner.id == ^item.id and not is_nil(runner.parked)),
      set: [parked: nil]
    )

    {:ok, get(item)}
  end

  def fence_actual(%{state: state}, %{"value" => "image_incompatible"})
      when state in @final_states,
      do: {:error, :conflict}

  def fence_actual(%{state: state}, _facts) when state in @final_states, do: :ok

  def fence_actual(item, facts) do
    case get(item) do
      %{held: :image_incompatible, actual: %{"value" => "image_incompatible"} = held} ->
        if Map.take(held, ~w(value run reason)) == Map.take(facts, ~w(value run reason)),
          do: :ok,
          else: {:error, :conflict}

      %{run: run} ->
        if facts["value"] == "image_incompatible" and facts["run"] < run,
          do: {:error, :conflict},
          else: :ok
    end
  end

  def report_actual(item, facts) do
    report = actual(get(item).actual, facts, now())

    item
    |> write([actual: report, run: report["run"]], facts["run"])
    |> tap(fn _ -> notify(item.work_order_id) end)
  end

  def report_session(item, facts, output) do
    runner = get(item)

    fields = [
      session: session(runner.session, facts, now()),
      setup_output_ciphertext: setup_output_ciphertext(runner, facts, output)
    ]

    item
    |> write(fields, facts["run"])
    |> tap(fn _ -> notify(item.work_order_id) end)
  end

  defp setup_output_ciphertext(runner, facts, output) do
    same_report? = Map.delete(runner.session || %{}, "since") == facts

    if WorkItemRunner.setup_output(runner) == output or
         (same_report? and runner.held != :gave_up),
       do: runner.setup_output_ciphertext,
       else: WorkItemRunner.encrypt_setup_output(output)
  end

  defp parked(%{"run" => run} = parked, run, _now), do: parked
  defp parked(_parked, run, now), do: %{"run" => run, "since" => now}

  defp actual(previous, facts, now) do
    previous = previous || %{}

    report =
      Map.merge(
        %{"crashes" => Map.get(previous, "crashes", 0), "run" => Map.get(previous, "run", 0)},
        facts
      )

    Map.put(report, "since", actual_since(previous, report, now))
  end

  defp actual_since(%{"since" => since} = previous, report, now) do
    if Map.delete(previous, "since") == report or still_running?(previous, report),
      do: since,
      else: now
  end

  defp actual_since(_previous, _report, now), do: now

  defp still_running?(%{"value" => "running", "run" => run}, %{"value" => "running", "run" => run}),
       do: true

  defp still_running?(_previous, _report), do: false

  defp session(%{"since" => _since} = previous, facts, now) do
    if Map.delete(previous, "since") == facts,
      do: previous,
      else: Map.put(facts, "since", now)
  end

  defp session(_previous, facts, now), do: Map.put(facts, "since", now)

  defp write(item, fields, run) do
    update = from(runner in WorkItemRunner, update: [set: ^fields])
    update = if is_nil(run), do: update, else: where(update, [runner], runner.run <= ^run)
    upsert(item, Map.new(fields), update)
  end

  defp upsert(item, fields, update) do
    row = Map.merge(fields, %{id: item.id, work_order_id: item.work_order_id})

    case Repo.insert_all(WorkItemRunner, [row],
           on_conflict: update,
           conflict_target: :id,
           returning: true
         ) do
      {1, [runner]} -> {:ok, runner}
      {0, []} -> {:error, :conflict}
    end
  end

  defp store_heartbeats(_floor_id, []), do: :ok

  defp store_heartbeats(floor_id, rows) do
    beats =
      from beat in values(rows, %{id: Ecto.UUID, heard: :map}),
        join: item in WorkItem,
        on: type(item.id, Ecto.UUID) == beat.id,
        join: work_order in WorkOrder,
        on: work_order.id == item.work_order_id,
        where: work_order.floor_id == ^floor_id and item.state not in ^@final_states,
        select: %{id: item.id, work_order_id: item.work_order_id, heard: beat.heard}

    {_count, changed} =
      Repo.insert_all(WorkItemRunner, beats,
        on_conflict:
          from(runner in WorkItemRunner,
            where: not runner.direct_heartbeat,
            where:
              fragment(
                "(EXCLUDED.heard->>'run') IS NULL OR ? <= (EXCLUDED.heard->>'run')::bigint",
                runner.run
              ),
            update: [set: [heard: fragment("EXCLUDED.heard")]]
          ),
        conflict_target: :id,
        returning: [:work_order_id]
      )

    changed
    |> Enum.map(& &1.work_order_id)
    |> Enum.uniq()
    |> Enum.each(&notify/1)
  end

  defp accepted_run(reported, current) do
    case Enum.filter(reported, &(&1 == :unknown or &1 >= current)) do
      [] -> :error
      [:unknown | _] -> {:ok, nil}
      [run | _] -> {:ok, run}
    end
  end

  defp heard(run, at), do: %{"at" => at, "run" => run}

  defp now, do: DateTime.utc_now() |> DateTime.to_iso8601()

  defp notify(work_order_id) do
    Phoenix.PubSub.broadcast(
      Matara.PubSub,
      topic(work_order_id),
      {:work_order_heartbeats, to_string(work_order_id)}
    )
  end
end
