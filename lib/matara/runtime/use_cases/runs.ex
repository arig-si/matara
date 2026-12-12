defmodule Matara.Runtime.UseCases.Runs do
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
  alias Matara.Runtime
  alias Matara.Runtime.ApprovalHistory
  alias Matara.Runtime.Queries
  alias Matara.Runtime.RunnerPrincipal
  alias Matara.Runtime.RunReport
  alias Matara.Runtime.RunStream
  alias Matara.Runtime.UseCases
  alias Matara.Runtime.Views.CurrentRun
  alias Matara.Runtime.Wanted
  alias Matara.Runtime.WorkItemRuns
  alias Matara.Work

  def get_runner_view(scope, work_item_id) do
    with {:ok, view} <- Work.get_worker_view(scope, work_item_id),
         do: {:ok, Queries.Runs.with_run(view)}
  end

  def get_runner_bootstrap(scope, work_item_id) do
    with {:ok, view} <- Work.get_worker_view(scope, work_item_id),
         {:ok, item} <- Work.find_work_item(work_item_id) do
      station = Map.fetch!(Revisions.station_launch_details([item.station_id]), item.station_id)

      {:ok,
       view
       |> Queries.Runs.with_run()
       |> Map.merge(%{
         floor_id: station.floor_id,
         floor_name: Map.fetch!(Floors.floor_names([station.floor_id]), station.floor_id),
         revision_id: station.revision_id,
         revision_number: station.revision_number,
         station: Map.put(view.station, :setup, station.setup)
       })}
    end
  end

  def extension_for_runner(scope, work_item_id, identifier) do
    with {:ok, item} <- Work.find_work_item(work_item_id),
         :ok <- Bodyguard.permit(Runtime, :read_extension, scope, item),
         do: Queries.Runs.extension(scope, item, identifier)
  end

  def report_heartbeat(scope, work_item_id, attrs) do
    with {:ok, item} <- authorize_runner(scope, :report_heartbeat, work_item_id),
         {:ok, run} <- RunReport.heartbeat(attrs),
         do: store_heartbeat(item, run)
  end

  def report_heartbeats(scope, floor_id, attrs) do
    with {:ok, floor_id} <- existing_floor(floor_id),
         :ok <- Bodyguard.permit(Runtime, :report_heartbeats, scope),
         {:ok, beats} <- RunReport.heartbeats(attrs) do
      store_reported_heartbeats(floor_id, beats)
      {:ok, %{}}
    end
  end

  def list_runs(scope, floor_id, page) do
    with {:ok, floor_id} <- existing_floor(floor_id),
         :ok <- Bodyguard.permit(Runtime, :list_runs, scope),
         {:ok, page} <-
           Work.list_work_item_states_on_floor(floor_id, Queries.Runs.unsettled_ids(), page) do
      runs = Queries.Runs.current_runs(Enum.map(page.data, & &1.id))
      stations = Revisions.station_launch_details(Enum.map(page.data, & &1.station_id))

      with {:ok, page} <- Page.map_page({:ok, page}, &run(&1, runs[&1.id], stations)),
           do: {:ok, %{page | next_after: page.next_after && to_string(page.next_after)}}
    end
  end

  def park_runner(scope, work_item_id) do
    with {:ok, item} <- authorize_runner(scope, :park, work_item_id), do: park(item)
  end

  def clear_parked(scope, work_item_id) do
    with {:ok, item} <- authorize_runner(scope, :clear_parked, work_item_id), do: unpark(item)
  end

  def report_actual(scope, work_item_id, attrs) do
    with {:ok, item} <- Work.find_work_item(work_item_id),
         :ok <- Bodyguard.permit(Runtime, :report_actual, scope, item),
         {:ok, facts} <- RunReport.actual(attrs),
         {:ok, row} <- store_actual(item, facts),
         {:ok, _runner} <-
           RunStream.execute(item.id, &WorkItemRuns.report_actual(&1, actual_params(item, row))),
         do: {:ok, Queries.Runs.runner(item)}
  end

  def report_session(scope, work_item_id, attrs) do
    with {:ok, item} <- authorize_runner(scope, :report_session, work_item_id),
         {:ok, facts, output} <- RunReport.session(attrs),
         {:ok, row} <- store_session(item, facts, output),
         {:ok, _runner} <-
           RunStream.execute(item.id, &WorkItemRuns.report_session(&1, session_params(item, row))),
         do: {:ok, Queries.Runs.runner(item)}
  end

  def retry_runner(scope, work_item_id, attrs) do
    with {:ok, item} <- Work.find_work_item(work_item_id),
         :ok <- Bodyguard.permit(Work, :clear_blocker, scope, item),
         {:ok, blocker_id} <- runtime_blocker(item) do
      with {:ok, _blocker} <-
             Work.clear_blocker(scope, to_string(item.id), blocker_id, attrs),
           do: {:ok, Repo.get!(CurrentRun, item.id)}
    end
  end

  def unblock(blocker) do
    if Repo.exists?(
         from runner in CurrentRun,
           where:
             runner.id == ^blocker.work_item_id and
               runner.blocker["id"] == ^to_string(blocker.blocker_id)
       ) do
      params = %{blocker_id: blocker.blocker_id, at: DateTime.utc_now()}
      RunStream.execute(blocker.work_item_id, &WorkItemRuns.unblock(&1, params))
    else
      {:ok, nil}
    end
  end

  defp runtime_blocker(item) do
    case Repo.one(from runner in CurrentRun, where: runner.id == ^item.id, select: runner.blocker) do
      %{"id" => id} ->
        {:ok, id}

      nil ->
        {:error, {:rule, "Work Item #{item.id} has no Blocker from the Runtime to retry."}}
    end
  end

  def mint_runner_token(scope, work_item_id, attrs) do
    with {:ok, item} <- Work.find_work_item(work_item_id),
         :ok <- Bodyguard.permit(Runtime, :mint_runner_token, scope, item),
         {:ok, %{run: run}} <- Input.parse_input(attrs, run: :positive),
         do: mint_token(item, run)
  end

  def revoke_runner_token(scope, token) do
    case Bodyguard.permit(Runtime, :revoke_runner_token, scope) do
      :ok -> revoke_token(token)
      {:error, :forbidden} -> {:error, :token_not_found}
    end
  end

  defp authorize_runner(scope, action, work_item_id) do
    with {:ok, item} <- Work.find_work_item(work_item_id),
         :ok <- Bodyguard.permit(Runtime, action, scope, item),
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

  defp run(row, runner, stations) do
    station = Map.fetch!(stations, row.station_id)

    with {:ok, profile} <- Revisions.selected_profile(station.profiles, row.profile) do
      {:ok,
       %{
         work_item_id: to_string(row.id),
         supplying_station_id: row.station_id,
         station_name: station.name,
         profile: profile,
         wanted: runtime_wanted(row, runner),
         actual: runner && runner.actual,
         image: station.image
       }}
    end
  end

  defp runtime_wanted(row, runner) do
    run = (runner && runner.run) || 0
    {value, reason} = Wanted.of_state(row.state)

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
          "since" => DateTime.to_iso8601(row.since),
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
      stopped: Work.work_item_ended?(item)
    }
  end

  defp session_params(item, %{session: session}) do
    {:ok, since, _offset} = DateTime.from_iso8601(session["since"])

    %{
      status: session["status"],
      reason: session["reason"],
      since: since,
      run: session["run"],
      stopped: Work.work_item_ended?(item)
    }
  end

  defp mint_token(item, run) do
    if Work.work_item_ended?(item),
      do:
        {:error,
         {:rule,
          "Work Item #{item.id} is stopped. You can only mint a runner token while it is not."}},
      else: mint_live_token(item, run)
  end

  defp mint_live_token(item, run) do
    principal = RunnerPrincipal.to_principal(%RunnerPrincipal{item_id: item.id, run_id: run})
    {:ok, worker} = Principal.dump(principal)

    with :ok <- check_mint_run(item, run),
         {:ok, {token, closed}} <-
           Repo.transact(fn ->
             with {:ok, token} <- Tokens.create(%AccessToken{principal: principal}),
                  {:ok, _work_order} <-
                    Work.assign_worker(Scope.system(), item.id, worker),
                  do: {:ok, {token, UseCases.Approvals.close_older_runs(item.id, run)}}
           end) do
      if closed != [], do: ApprovalHistory.notify(item.work_order_id)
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
         {:item, {:ok, _item}} <- {:item, Work.fetch_work_item(item_id)},
         {:delete, {:ok, closed}} <-
           {:delete,
            Repo.transact(fn ->
              with :ok <- Tokens.delete(token.id),
                   do: {:ok, UseCases.Approvals.close_run(item_id, run)}
            end)} do
      Tokens.notify_revoked(token.id)

      for work_order_id <- Enum.uniq(Enum.map(closed, & &1.work_order_id)),
          do: ApprovalHistory.notify(work_order_id)

      {:ok, token}
    else
      {:item, {:error, :not_found}} -> {:error, :work_item_not_found}
      {:delete, {:error, :not_found}} -> {:error, :token_not_found}
      error -> error
    end
  end

  defp store_heartbeat(item, run) do
    if Work.work_item_ended?(item),
      do: {:ok, Queries.Runs.runner(item)},
      else: write(item, [heard: heard(run, now()), direct_heartbeat: true], run)
  end

  defp store_reported_heartbeats(floor_id, beats) do
    ids = Map.keys(beats)

    runs =
      from(runner in CurrentRun,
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

  defp park(item) do
    runner = Queries.Runs.runner(item)

    if Work.work_item_ended?(item),
      do: {:ok, runner},
      else: write(item, [parked: parked(runner.parked, runner.run, now())], nil)
  end

  defp unpark(item) do
    if idle_for_budget?(item),
      do: {:ok, Queries.Runs.runner(item)},
      else: clear_parked_mark(item)
  end

  defp idle_for_budget?(item), do: Wanted.of_state(item.state) == {"idle", "budget"}

  defp clear_parked_mark(item) do
    Repo.update_all(
      from(runner in CurrentRun, where: runner.id == ^item.id and not is_nil(runner.parked)),
      set: [parked: nil]
    )

    {:ok, Queries.Runs.runner(item)}
  end

  defp store_actual(item, facts) do
    report = actual(Queries.Runs.runner(item).actual, facts, now())

    write(item, [actual: report, run: report["run"]], facts["run"])
  end

  defp store_session(item, facts, output) do
    fields = [
      session: session(Queries.Runs.runner(item).session, facts, now()),
      setup_output_ciphertext: CurrentRun.encrypt_setup_output(output)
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
    update = from(runner in CurrentRun, update: [set: ^fields])
    update = if is_nil(run), do: update, else: where(update, [runner], runner.run <= ^run)
    upsert(item, Map.new(fields), update)
  end

  defp upsert(item, fields, update) do
    row = Map.merge(fields, %{id: item.id, work_order_id: item.work_order_id})

    case Repo.insert_all(CurrentRun, [row],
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
    on_floor = Work.work_items_on_floor(floor_id, Enum.map(rows, & &1.id))
    stopped = Work.ended_work_items(Map.keys(on_floor))

    beats =
      for {id, work_order_id} <- on_floor,
          not Map.has_key?(stopped, id),
          do: %{id: id, work_order_id: work_order_id, heard: heard_for(rows, id)}

    Repo.insert_all(CurrentRun, beats,
      on_conflict:
        from(runner in CurrentRun,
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

  defp heard_for(rows, id) do
    uuid = TypeID.uuid(id)
    Enum.find_value(rows, &(&1.id == uuid && &1.heard))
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
