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
  alias Matara.Runtime.WorkItemRuns
  alias Matara.Work

  def get_runner_view(scope, work_item_id) do
    with {:ok, view} <- Work.get_worker_view(scope, work_item_id),
         do: {:ok, Queries.Runs.with_run(view)}
  end

  def get_runner_work_item(scope, work_item_id) do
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

  def get_runner_setup(scope, work_item_id) do
    with {:ok, item} <- Work.find_work_item(work_item_id),
         do: Revisions.station_setup(scope, item.station_id)
  end

  def get_runner_skill_file(scope, work_item_id, name) do
    with {:ok, item} <- Work.find_work_item(work_item_id),
         do: Revisions.station_skill_file(scope, item.station_id, name)
  end

  def mcp_server_for_runner(scope, work_item_id, name) do
    with {:ok, item} <- Work.find_work_item(work_item_id),
         do: Revisions.station_mcp_server(scope, item.station_id, name)
  end

  def extension_for_runner(%Scope{}, work_item_id, identifier) do
    with {:ok, item} <- Work.find_work_item(work_item_id),
         do: Queries.Runs.extension(item, identifier)
  end

  def report_heartbeat(%Scope{}, work_item_id, attrs) do
    with {:ok, item} <- Work.find_work_item(work_item_id),
         {:ok, run} <- RunReport.heartbeat(attrs),
         do: store_heartbeat(item, run)
  end

  def list_runs(%Scope{}, floor_id, page) do
    with {:ok, floor_id} <- existing_floor(floor_id),
         {:ok, page} <-
           Work.list_work_item_states_on_floor(floor_id, Queries.Runs.unsettled_ids(), page) do
      runs = Queries.Runs.current_runs(Enum.map(page.data, & &1.id))
      stations = Revisions.station_launch_details(Enum.map(page.data, & &1.station_id))

      with {:ok, page} <- Page.map_page({:ok, page}, &run(&1, runs[&1.id], stations)),
           do: {:ok, %{page | next_after: page.next_after && to_string(page.next_after)}}
    end
  end

  def park_runner(%Scope{}, work_item_id) do
    with {:ok, item} <- Work.find_work_item(work_item_id), do: park(item)
  end

  def clear_parked(%Scope{}, work_item_id) do
    with {:ok, item} <- Work.find_work_item(work_item_id), do: unpark(item)
  end

  def report_state(%Scope{}, work_item_id, attrs) do
    with {:ok, item} <- Work.find_work_item(work_item_id),
         {:ok, facts} <- RunReport.state(attrs),
         {:ok, row} <- store_state(item, facts),
         {:ok, _runs} <-
           RunStream.execute(item.id, &WorkItemRuns.report_state(&1, state_params(item, row))),
         do: {:ok, Queries.Runs.current_run_for(item)}
  end

  def report_session(%Scope{}, work_item_id, attrs) do
    with {:ok, item} <- Work.find_work_item(work_item_id),
         {:ok, facts, output} <- RunReport.session(attrs),
         {:ok, row} <- store_session(item, facts, output),
         {:ok, _runs} <-
           RunStream.execute(item.id, &WorkItemRuns.report_session(&1, session_params(item, row))),
         do: {:ok, Queries.Runs.current_run_for(item)}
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
         from current_run in CurrentRun,
           where:
             current_run.id == ^blocker.work_item_id and
               current_run.blocker["id"] == ^to_string(blocker.blocker_id)
       ) do
      params = %{blocker_id: blocker.blocker_id, at: DateTime.utc_now()}
      RunStream.execute(blocker.work_item_id, &WorkItemRuns.unblock(&1, params))
    else
      {:ok, nil}
    end
  end

  defp runtime_blocker(item) do
    case Repo.one(
           from current_run in CurrentRun,
             where: current_run.id == ^item.id,
             select: current_run.blocker
         ) do
      %{"id" => id} ->
        {:ok, id}

      nil ->
        {:error, {:rule, "Work Item #{item.id} has no Blocker from the Runtime to retry."}}
    end
  end

  def mint_runner_token(%Scope{}, work_item_id, attrs) do
    with {:ok, item} <- Work.find_work_item(work_item_id),
         {:ok, %{run: run}} <- Input.parse_input(attrs, run: :positive),
         do: mint_token(item, run)
  end

  def revoke_runner_token(scope, token) do
    case Bodyguard.permit(Runtime, :revoke_runner_token, scope) do
      :ok -> revoke_token(token)
      {:error, :forbidden} -> {:error, :token_not_found}
    end
  end

  defp existing_floor(floor_id) do
    with {:ok, id} <- Input.parse_uuid(floor_id),
         true <- Floors.floor_exists?(id) do
      {:ok, id}
    else
      _ -> {:error, :not_found}
    end
  end

  defp run(row, current_run, stations) do
    station = Map.fetch!(stations, row.station_id)

    with {:ok, profile} <- Revisions.selected_profile(station.profiles, row.profile) do
      {:ok,
       %{
         work_item_id: to_string(row.id),
         supplying_station_id: row.station_id,
         station_name: station.name,
         profile: profile,
         desired_state: CurrentRun.desired_state(current_run, row),
         state: current_run && current_run.state,
         image: station.image
       }}
    end
  end

  defp state_params(item, %{state: state}) do
    %{
      value: state["value"],
      crashes: state["crashes"],
      reason: state["reason"],
      run: state["run"],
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
    principal = RunnerPrincipal.to_principal(%RunnerPrincipal{item_id: item.id})
    {:ok, worker} = Principal.dump(principal)

    with {:ok, {token, revoked, closed}} <-
           Repo.transact(fn ->
             with {:ok, _current_run} <- write(item, [run: run], run),
                  revoked = Tokens.delete_all(principal),
                  {:ok, token} <- Tokens.create(%AccessToken{principal: principal}),
                  {:ok, _work_order} <- Work.assign_worker(Scope.system(), item.id, worker),
                  do: {:ok, {token, revoked, UseCases.Approvals.close_older_runs(item.id, run)}}
           end) do
      Enum.each(revoked, &Tokens.notify_revoked/1)
      if closed != [], do: ApprovalHistory.notify(item.work_order_id)
      {:ok, Map.take(token, [:id, :token])}
    end
  end

  defp revoke_token(token) do
    with {:ok, %RunnerPrincipal{item_id: item_id}} <-
           RunnerPrincipal.from_principal(token.principal),
         {:item, {:ok, _item}} <- {:item, Work.fetch_work_item(item_id)},
         {:delete, {:ok, closed}} <-
           {:delete,
            Repo.transact(fn ->
              with :ok <- Tokens.delete(token.id),
                   do: {:ok, UseCases.Approvals.close_runner(item_id)}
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
      do: {:ok, Queries.Runs.current_run_for(item)},
      else: write(item, [heard: heard(run, now())], run)
  end

  defp park(item) do
    current_run = Queries.Runs.current_run_for(item)

    if Work.work_item_ended?(item),
      do: {:ok, current_run},
      else: write(item, [parked: parked(current_run.parked, current_run.run, now())], nil)
  end

  defp unpark(item) do
    if idle_for_budget?(item),
      do: {:ok, Queries.Runs.current_run_for(item)},
      else: clear_parked_mark(item)
  end

  defp idle_for_budget?(item), do: item.state == "paused"

  defp clear_parked_mark(item) do
    Repo.update_all(
      from(current_run in CurrentRun,
        where: current_run.id == ^item.id and not is_nil(current_run.parked)
      ),
      set: [parked: nil]
    )

    {:ok, Queries.Runs.current_run_for(item)}
  end

  defp store_state(item, facts) do
    report = next_state(Queries.Runs.current_run_for(item).state, facts, now())

    run = if facts["run"], do: [run: facts["run"]], else: []

    write(item, [state: report] ++ run, facts["run"])
  end

  defp store_session(item, facts, output) do
    fields = [
      session: session(Queries.Runs.current_run_for(item).session, facts, now()),
      setup_output_ciphertext: CurrentRun.encrypt_setup_output(output)
    ]

    write(item, fields, facts["run"])
  end

  defp parked(%{"run" => run} = parked, run, _now), do: parked
  defp parked(_parked, run, now), do: %{"run" => run, "since" => now}

  defp next_state(previous, facts, now) do
    previous = previous || %{}

    report =
      Map.merge(
        %{"crashes" => Map.get(previous, "crashes", 0), "run" => Map.get(previous, "run", 0)},
        facts
      )

    Map.put(report, "since", state_since(previous, report, now))
  end

  defp state_since(%{"since" => since} = previous, report, now) do
    if Map.delete(previous, "since") == report or still_running?(previous, report),
      do: since,
      else: now
  end

  defp state_since(_previous, _report, now), do: now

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
    update = from(current_run in CurrentRun, update: [set: ^fields])

    update =
      if is_nil(run), do: update, else: where(update, [current_run], current_run.run <= ^run)

    upsert(item, Map.new(fields), update)
  end

  defp upsert(item, fields, update) do
    row = Map.merge(fields, %{id: item.id, work_order_id: item.work_order_id})

    case Repo.insert_all(CurrentRun, [row],
           on_conflict: update,
           conflict_target: :id,
           returning: true
         ) do
      {1, [current_run]} -> {:ok, current_run}
      {0, []} -> {:error, :conflict}
    end
  end

  defp heard(run, at), do: %{"at" => at, "run" => run}

  defp now, do: DateTime.to_iso8601(DateTime.utc_now())
end
