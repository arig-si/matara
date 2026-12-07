defmodule Matara.Work.Evented.Runners do
  @moduledoc """
  Keeps what runners report about their Work Items in `work_item_runners`, one
  row per Work Item. Each report is one statement that inserts the row or
  updates it, and refuses a report of a Run earlier than the row's `run`. It
  appends no event.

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
    heard = heard(run, now())

    update =
      from runner in WorkItemRunner,
        where: runner.run <= ^run,
        update: [set: [heard: ^heard, direct_heartbeat: true]]

    with {:ok, runner} <- upsert(item, %{heard: heard, direct_heartbeat: true}, update) do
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
    since = now()

    update =
      from runner in WorkItemRunner,
        update: [
          set: [
            parked:
              fragment(
                "CASE WHEN ?->'run' = to_jsonb(?) THEN ? ELSE jsonb_build_object('run', ?, 'since', ?::text) END",
                runner.parked,
                runner.run,
                runner.parked,
                runner.run,
                ^since
              )
          ]
        ]

    upsert(item, %{parked: %{"run" => 0, "since" => since}}, update)
  end

  def clear_parked(%{state: "paused"} = item), do: {:ok, get(item)}

  def clear_parked(item) do
    Repo.update_all(
      from(runner in WorkItemRunner, where: runner.id == ^item.id and not is_nil(runner.parked)),
      set: [parked: nil]
    )

    {:ok, get(item)}
  end

  def report_actual(item, facts) do
    since = now()
    run = facts["run"]

    report =
      %{"crashes" => 0, "run" => 0}
      |> Map.merge(facts)
      |> Map.put("since", since)

    update =
      from runner in WorkItemRunner,
        where: is_nil(type(^run, :integer)) or runner.run <= type(^run, :integer),
        update: [
          set: [
            actual:
              fragment(
                """
                (SELECT report || jsonb_build_object('since',
                   CASE WHEN ? - 'since' = report
                          OR (?->>'value' = 'running' AND report->>'value' = 'running'
                              AND ?->'run' = report->'run')
                        THEN ?->'since'
                        ELSE to_jsonb(?::text) END)
                 FROM (SELECT jsonb_build_object('crashes', coalesce(?->'crashes', '0'::jsonb),
                                                 'run', coalesce(?->'run', '0'::jsonb)) || ? AS report) AS reported)
                """,
                runner.actual,
                runner.actual,
                runner.actual,
                runner.actual,
                ^since,
                runner.actual,
                runner.actual,
                type(^facts, :map)
              ),
            run: fragment("coalesce(?, ?)", type(^run, :integer), runner.run)
          ]
        ]

    upsert(item, %{actual: report, run: report["run"]}, update)
  end

  def report_session(item, facts, output) do
    since = now()
    ciphertext = WorkItemRunner.encrypt_setup_output(output)

    update =
      from runner in WorkItemRunner,
        where: runner.run <= ^facts["run"],
        update: [
          set: [
            session:
              fragment(
                "CASE WHEN ? - 'since' = ? THEN ? ELSE ? || jsonb_build_object('since', ?::text) END",
                runner.session,
                type(^facts, :map),
                runner.session,
                type(^facts, :map),
                ^since
              ),
            setup_output_ciphertext: ^ciphertext
          ]
        ]

    upsert(
      item,
      %{session: Map.put(facts, "since", since), setup_output_ciphertext: ciphertext},
      update
    )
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
