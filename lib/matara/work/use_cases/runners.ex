defmodule Matara.Work.UseCases.Runners do
  @moduledoc false

  import Ecto.Query

  alias Matara.Access.AccessToken
  alias Matara.Access.Principal
  alias Matara.Access.Scope
  alias Matara.Access.Tokens
  alias Matara.Floors
  alias Matara.Input
  alias Matara.Page
  alias Matara.Repo
  alias Matara.Revisions
  alias Matara.Work
  alias Matara.Work.History
  alias Matara.Work.Ids
  alias Matara.Work.Queries
  alias Matara.Work.Runner
  alias Matara.Work.RunnerPrincipal
  alias Matara.Work.RunnerReport
  alias Matara.Work.RunnerStream
  alias Matara.Work.UseCases
  alias Matara.Work.Views.WorkItem
  alias Matara.Work.Views.WorkItemRunner
  alias Matara.Work.Views.WorkOrder
  alias Matara.Work.WorkItemState

  @ended_states WorkItemState.ended_strings()

  def get_runner_view(scope, work_item_id) do
    with {:ok, item} <- authorize_own_work_item(scope, :read_runner_view, work_item_id),
         do: Queries.Runners.runner_view(scope, item)
  end

  def get_runner_bootstrap(scope, work_item_id) do
    with {:ok, item} <- authorize_own_work_item(scope, :read_runner_view, work_item_id),
         do: Queries.Runners.runner_bootstrap(scope, item)
  end

  def get_runner_wake(scope, work_item_id) do
    with {:ok, item} <- authorize_own_work_item(scope, :read_inbox, work_item_id),
         do: {:ok, Queries.Runners.runner_wake(item)}
  end

  def extension_for_runner(scope, work_item_id, identifier) do
    with {:ok, item} <- Queries.WorkItems.find_item(work_item_id),
         :ok <- Bodyguard.permit(Work, :read_extension, scope, item),
         do: Queries.Runners.extension(scope, item.id, identifier)
  end

  def report_heartbeat(scope, work_item_id, attrs) do
    with {:ok, item} <- authorize_runner(scope, :report_heartbeat, work_item_id),
         {:ok, run} <- RunnerReport.heartbeat(attrs),
         do: store_heartbeat(item, run)
  end

  def report_heartbeats(scope, floor_id, attrs) do
    with {:ok, floor_id} <- existing_floor(floor_id),
         :ok <- Bodyguard.permit(Work, :report_heartbeats, scope),
         {:ok, beats} <- RunnerReport.heartbeats(attrs) do
      store_reported_heartbeats(floor_id, beats)
      {:ok, %{}}
    end
  end

  def list_runs(scope, floor_id, page) do
    with {:ok, floor_id} <- existing_floor(floor_id),
         :ok <- Bodyguard.permit(Work, :list_runs, scope),
         {:ok, page} <-
           floor_id
           |> Queries.Runners.runs()
           |> Page.paginate(:id, page, & &1, Ids.work_item_id_format())
           |> Page.map_page(&run/1) do
      {:ok, %{page | next_after: page.next_after && to_string(page.next_after)}}
    end
  end

  def park_runner(scope, work_item_id) do
    with {:ok, item} <- authorize_runner(scope, :park, work_item_id), do: park(item)
  end

  def clear_parked(scope, work_item_id) do
    with {:ok, item} <- authorize_runner(scope, :clear_parked, work_item_id), do: unpark(item)
  end

  def report_actual(scope, work_item_id, attrs) do
    with {:ok, item} <- Queries.WorkItems.find_item(work_item_id),
         :ok <- Bodyguard.permit(Work, :report_actual, scope, item),
         {:ok, facts} <- RunnerReport.actual(attrs),
         {:ok, row} <- store_actual(item, facts),
         {:ok, _runner} <-
           RunnerStream.execute(item.id, &Runner.report_actual(&1, actual_params(item, row))),
         do: {:ok, Queries.Runners.runner(item)}
  end

  def report_session(scope, work_item_id, attrs) do
    with {:ok, item} <- authorize_runner(scope, :report_session, work_item_id),
         {:ok, facts, output} <- RunnerReport.session(attrs),
         {:ok, row} <- store_session(item, facts, output),
         {:ok, _runner} <-
           RunnerStream.execute(item.id, &Runner.report_session(&1, session_params(item, row))),
         do: {:ok, Queries.Runners.runner(item)}
  end

  def retry_runner(scope, work_item_id, attrs) do
    with {:ok, item} <- Queries.WorkItems.find_item(work_item_id),
         :ok <- Bodyguard.permit(Work, :clear_blocker, scope, item),
         {:ok, blocker_id} <- runtime_blocker(item) do
      with {:ok, _blocker} <-
             UseCases.WorkItems.clear_blocker(scope, to_string(item.id), blocker_id, attrs),
           do: {:ok, Repo.get!(WorkItemRunner, item.id)}
    end
  end

  def unblock(blocker) do
    if Repo.exists?(
         from runner in WorkItemRunner,
           where:
             runner.id == ^blocker.work_item_id and
               runner.blocker["id"] == ^to_string(blocker.blocker_id)
       ) do
      params = %{blocker_id: blocker.blocker_id, at: DateTime.utc_now()}
      RunnerStream.execute(blocker.work_item_id, &Runner.unblock(&1, params))
    else
      {:ok, nil}
    end
  end

  defp runtime_blocker(item) do
    case Repo.one(
           from runner in WorkItemRunner, where: runner.id == ^item.id, select: runner.blocker
         ) do
      %{"id" => id} ->
        {:ok, id}

      nil ->
        {:error, {:rule, "Work Item #{item.id} has no Blocker from the Runtime to retry."}}
    end
  end

  def mint_runner_token(scope, work_item_id, attrs) do
    with {:ok, item} <- Queries.WorkItems.find_item(work_item_id),
         :ok <- Bodyguard.permit(Work, :mint_runner_token, scope, item),
         {:ok, %{run: run}} <- Input.parse_input(attrs, run: :positive),
         do: mint_token(item, run)
  end

  def revoke_runner_token(scope, token) do
    case Bodyguard.permit(Work, :revoke_runner_token, scope) do
      :ok -> revoke_token(token)
      {:error, :forbidden} -> {:error, :token_not_found}
    end
  end

  defp authorize_own_work_item(scope, action, work_item_id) do
    with {:ok, item} <- Queries.WorkItems.fetch(work_item_id),
         :ok <- Bodyguard.permit(Work, action, scope, item),
         do: {:ok, item}
  end

  defp authorize_runner(scope, action, work_item_id) do
    with {:ok, item} <- Queries.WorkItems.find_item(work_item_id),
         :ok <- Bodyguard.permit(Work, action, scope, item),
         do: {:ok, item}
  end

  defp existing_floor(floor_id) do
    with {:ok, id} <- Input.parse_uuid(floor_id),
         true <- Floors.floor_exists?(id) do
      {:ok, id}
    else
      _ -> {:error, :not_found}
    end
  end

  defp run(row) do
    with {:ok, profile} <- Revisions.selected_profile(row.profiles, row.profile_name) do
      {:ok,
       %{
         work_item_id: to_string(row.id),
         supplying_station_id: row.supplying_station_id,
         station_name: row.station_name,
         profile: profile,
         wanted: runtime_wanted(row, row.runner),
         actual: row.actual,
         image: row.image
       }}
    end
  end

  defp runtime_wanted(row, runner) do
    run = (runner && runner.run) || 0
    {value, reason} = WorkItemState.runner_wanted(row.state)

    case runner && runner.blocker do
      %{"reason" => reason, "detail" => detail, "since" => since}
      when value != "stopped" ->
        %{
          "value" => "idle",
          "reason" => "held_" <> reason,
          "detail" => detail,
          "since" => since,
          "run" => run
        }

      _ ->
        %{
          "value" => value,
          "reason" => reason,
          "detail" => nil,
          "since" => DateTime.to_iso8601(row.state_changed_at),
          "run" => run
        }
    end
  end

  defp actual_params(item, %{actual: actual}) do
    %{
      value: actual["value"],
      crashes: actual["crashes"],
      reason: actual["reason"],
      run: actual["run"],
      work_item_state: item.state
    }
  end

  defp session_params(item, %{session: session}) do
    {:ok, since, _offset} = DateTime.from_iso8601(session["since"])

    %{
      status: session["status"],
      reason: session["reason"],
      since: since,
      run: session["run"],
      work_item_state: item.state
    }
  end

  defp mint_token(%{state: state} = item, _run) when state in @ended_states do
    {:error,
     {:rule,
      "Work Item #{item.id} is #{state}. You can only mint a runner token while it is " <>
        "in_handoff or pushed_back or in_work or paused or in_review."}}
  end

  defp mint_token(item, run) do
    principal = RunnerPrincipal.to_principal(%RunnerPrincipal{item_id: item.id, run_id: run})
    {:ok, worker} = Principal.dump(principal)

    with :ok <- check_mint_run(item, run),
         {:ok, {token, closed}} <-
           Repo.transact(fn ->
             with {:ok, token} <- Tokens.create(%AccessToken{principal: principal}),
                  {:ok, _work_order} <-
                    UseCases.WorkItems.assign_worker(Scope.system(), item.id, worker),
                  do: {:ok, {token, UseCases.Approvals.close_older_runs(item.id, run)}}
           end) do
      if closed != [], do: History.notify(item.work_order_id)
      {:ok, Map.take(token, [:id, :token])}
    end
  end

  defp check_mint_run(%{worker: worker}, run) when is_binary(worker) do
    with {:ok, principal} <- Principal.load(worker),
         {:ok, %RunnerPrincipal{run_id: assigned}} when assigned > run <-
           RunnerPrincipal.from_principal(principal) do
      {:error, :conflict}
    else
      _ -> :ok
    end
  end

  defp check_mint_run(_item, _run), do: :ok

  defp revoke_token(token) do
    with {:ok, %RunnerPrincipal{item_id: item_id, run_id: run}} <-
           RunnerPrincipal.from_principal(token.principal),
         {:item, {:ok, _item}} <- {:item, Queries.WorkItems.fetch(item_id)},
         {:delete, {:ok, closed}} <-
           {:delete,
            Repo.transact(fn ->
              with :ok <- Tokens.delete(token.id),
                   do: {:ok, UseCases.Approvals.close_run(item_id, run)}
            end)} do
      Tokens.notify_revoked(token.id)

      for work_order_id <- Enum.uniq(Enum.map(closed, & &1.work_order_id)),
          do: History.notify(work_order_id)

      {:ok, token}
    else
      {:item, {:error, :not_found}} -> {:error, :work_item_not_found}
      {:delete, {:error, :not_found}} -> {:error, :token_not_found}
      error -> error
    end
  end

  defp store_heartbeat(%{state: state} = item, _run) when state in @ended_states,
    do: {:ok, Queries.Runners.runner(item)}

  defp store_heartbeat(item, run),
    do: write(item, [heard: heard(run, now()), direct_heartbeat: true], run)

  defp store_reported_heartbeats(floor_id, beats) do
    ids = Map.keys(beats)

    runs =
      from(runner in WorkItemRunner,
        where: runner.id in ^ids,
        select: {type(runner.id, Ecto.UUID), runner.run}
      )
      |> Repo.all()
      |> Map.new()

    at = now()

    rows =
      for {id, reported} <- beats,
          {:ok, run} <- [accepted_run(reported, Map.get(runs, id, 0))],
          do: %{id: id, heard: heard(run, at)}

    store_heartbeats(floor_id, rows)
  end

  defp park(%{state: state} = item) when state in @ended_states,
    do: {:ok, Queries.Runners.runner(item)}

  defp park(item) do
    runner = Queries.Runners.runner(item)
    write(item, [parked: parked(runner.parked, runner.run, now())], nil)
  end

  defp unpark(%{state: "paused"} = item), do: {:ok, Queries.Runners.runner(item)}

  defp unpark(item) do
    Repo.update_all(
      from(runner in WorkItemRunner, where: runner.id == ^item.id and not is_nil(runner.parked)),
      set: [parked: nil]
    )

    {:ok, Queries.Runners.runner(item)}
  end

  defp store_actual(item, facts) do
    report = actual(Queries.Runners.runner(item).actual, facts, now())

    write(item, [actual: report, run: report["run"]], facts["run"])
  end

  defp store_session(item, facts, output) do
    fields = [
      session: session(Queries.Runners.runner(item).session, facts, now()),
      setup_output_ciphertext: WorkItemRunner.encrypt_setup_output(output)
    ]

    write(item, fields, facts["run"])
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
        where: work_order.floor_id == ^floor_id and item.state not in ^@ended_states,
        select: %{id: item.id, work_order_id: item.work_order_id, heard: beat.heard}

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
      conflict_target: :id
    )
  end

  defp accepted_run(reported, current) do
    case Enum.filter(reported, &(&1 == :unknown or &1 >= current)) do
      [] -> :error
      [:unknown | _] -> {:ok, nil}
      [run | _] -> {:ok, run}
    end
  end

  defp heard(run, at), do: %{"at" => at, "run" => run}

  defp now, do: DateTime.to_iso8601(DateTime.utc_now())
end
