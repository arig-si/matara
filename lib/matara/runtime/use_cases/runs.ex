defmodule Matara.Runtime.UseCases.Runs do
  @moduledoc false

  import Ecto.Query

  alias Matara.Access.AccessToken
  alias Matara.Access.Scope
  alias Matara.Access.Tokens
  alias Matara.Encryption
  alias Matara.Extensions
  alias Matara.Floors
  alias Matara.Ids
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
  alias Matara.Runtime.Views.Run
  alias Matara.Runtime.Workers.RunnerTokenCleanup
  alias Matara.Runtime.WorkItemRuns
  alias Matara.Work

  @setup_output_salt "work item setup output"

  def fetch_runner_work_item(scope, work_item_id),
    do: {:ok, Work.get_work_item!(scope, work_item_id)}

  def fetch_runner_station(scope, work_item_id) do
    with {:ok, item} <- Work.fetch_work_item(work_item_id),
         do: Revisions.fetch_runner_station(scope, item.station_id, item.profile)
  end

  def list_runner_handoff_destinations(scope, work_item_id) do
    with {:ok, item} <- Work.fetch_work_item(work_item_id),
         do: Revisions.list_handoff_destinations(scope, item.station_id)
  end

  def fetch_runner_revision(scope, work_item_id) do
    with {:ok, station} <- runner_station(work_item_id),
         do: Revisions.fetch_revision(scope, station.revision_id)
  end

  def fetch_runner_floor(scope, work_item_id) do
    with {:ok, station} <- runner_station(work_item_id),
         do: Floors.fetch_floor(scope, station.floor_id)
  end

  defp runner_station(work_item_id) do
    with {:ok, item} <- Work.fetch_work_item(work_item_id),
         do:
           {:ok, Map.fetch!(Revisions.station_launch_details([item.station_id]), item.station_id)}
  end

  def fetch_runner_setup(scope, work_item_id) do
    with {:ok, item} <- Work.fetch_work_item(work_item_id),
         do: Revisions.station_setup(scope, item.station_id)
  end

  def fetch_runner_skill_file(scope, work_item_id, name) do
    with {:ok, item} <- Work.fetch_work_item(work_item_id),
         do: Revisions.station_skill_file(scope, item.station_id, name)
  end

  def mcp_server_for_runner(scope, work_item_id, name) do
    with {:ok, item} <- Work.fetch_work_item(work_item_id),
         do: Revisions.station_mcp_server(scope, item.station_id, name)
  end

  def extension_for_runner(%Scope{}, work_item_id, identifier) do
    with {:ok, item} <- Work.fetch_work_item(work_item_id),
         do: extension(item, identifier)
  end

  def report_heartbeat(%Scope{}, work_item_id, attrs) do
    with {:ok, item} <- Work.fetch_work_item(work_item_id),
         {:ok, run} <- RunReport.heartbeat(attrs),
         {:ok, current_run} <- store_heartbeat(item, run),
         do: {:ok, reported(current_run)}
  end

  def list_runs(%Scope{}, floor_id, page) do
    with :ok <- existing_floor(floor_id),
         {:ok, page} <-
           Work.list_work_item_states_on_floor(
             floor_id,
             Repo.all(Queries.Runs.unsettled_ids()),
             page
           ) do
      runs = current_runs(Enum.map(page.data, & &1.id))

      {:ok,
       %{
         page
         | data: Enum.map(page.data, &run(&1, runs[&1.id])),
           next_after: page.next_after && to_string(page.next_after)
       }}
    end
  end

  def get_current_run!(scope, work_item_id) do
    item = Work.get_work_item!(scope, work_item_id)
    CurrentRun |> Repo.get!(item.id) |> derive_one()
  end

  def list_current_runs(scope, work_order_id, page) do
    work_order = Work.get_work_order!(scope, work_order_id)

    with {:ok, page} <-
           work_order.id
           |> Queries.Runs.of_work_order()
           |> Page.paginate(:id, page, & &1, Ids.work_item_id_format()),
         do:
           {:ok,
            %{
              page
              | data: derive(page.data),
                next_after: page.next_after && to_string(page.next_after)
            }}
  end

  defp derive_one(run), do: run |> List.wrap() |> derive() |> hd()

  defp reported(run),
    do: CurrentRun.derive(run, Map.fetch!(Work.work_item_states([run.id]), run.id))

  defp derive(runs) do
    states = runs |> Enum.map(& &1.id) |> Work.work_item_states()

    Enum.map(runs, fn run ->
      state = Map.fetch!(states, run.id)
      shown = if CurrentRun.shows_setup_output?(run, state), do: setup_output(run)
      %{CurrentRun.derive(run, state) | setup_output: shown}
    end)
  end

  def park_runner(%Scope{}, work_item_id) do
    with {:ok, item} <- Work.fetch_work_item(work_item_id), do: park(item)
  end

  def clear_parked(%Scope{}, work_item_id) do
    with {:ok, item} <- Work.fetch_work_item(work_item_id), do: unpark(item)
  end

  def report_state(%Scope{}, work_item_id, attrs) do
    with {:ok, item} <- Work.fetch_work_item(work_item_id),
         {:ok, facts} <- RunReport.state(attrs),
         {:ok, row} <- store_state(item, facts),
         {:ok, _runs} <-
           RunStream.execute(item.id, &WorkItemRuns.report_state(&1, state_params(item, row))),
         do: {:ok, item |> current_run_for() |> reported()}
  end

  def report_session(%Scope{}, work_item_id, attrs) do
    with {:ok, item} <- Work.fetch_work_item(work_item_id),
         {:ok, facts, output} <- RunReport.session(attrs),
         {:ok, row} <- store_session(item, facts, output),
         {:ok, _runs} <-
           RunStream.execute(item.id, &WorkItemRuns.report_session(&1, session_params(item, row))),
         do: {:ok, item |> current_run_for() |> reported()}
  end

  def retry_runner(scope, work_item_id, attrs) do
    with {:ok, item} <- Work.fetch_work_item(work_item_id),
         :ok <- Bodyguard.permit(Work, :clear_blocker, scope, item),
         {:ok, blocker_id} <- runtime_blocker(item),
         do: Work.clear_blocker(scope, to_string(item.id), blocker_id, attrs)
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
    with {:ok, item} <- Work.fetch_work_item(work_item_id),
         {:ok, %{run: run}} <- Input.parse_input(attrs, run: :positive),
         do: mint_token(item, run)
  end

  def revoke_runner_token(scope, token) do
    with :ok <- Bodyguard.permit(Runtime, :revoke_runner_token, scope), do: revoke_token(token)
  end

  defp existing_floor(floor_id) do
    if Floors.floor_exists?(floor_id), do: :ok, else: {:error, :not_found}
  end

  defp run(row, current_run) do
    %Run{
      work_item_id: to_string(row.id),
      station_id: row.station_id,
      desired_state: CurrentRun.desired_state(current_run, row),
      state: current_run && current_run.state
    }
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

    with {:ok, _} <- write(item, [run: run], run),
         old_token_ids = Tokens.ids_for(principal),
         {:ok, token} <- Tokens.create(%AccessToken{principal: principal}),
         {:ok, _} <- RunnerTokenCleanup.enqueue(item.id, run, old_token_ids) do
      {:ok, Map.take(token, [:id, :token])}
    end
  end

  defp revoke_token(token) do
    with {:ok, %RunnerPrincipal{item_id: item_id}} <-
           RunnerPrincipal.from_principal(token.principal),
         {:ok, _item} <- Work.fetch_work_item(item_id),
         {:ok, closed} <-
           Repo.transact(fn ->
             with :ok <- Tokens.delete(token.id),
                  do: {:ok, UseCases.Approvals.close_runner(item_id)}
           end) do
      Tokens.notify_revoked(token.id)

      for work_order_id <- Enum.uniq(Enum.map(closed, & &1.work_order_id)),
          do: ApprovalHistory.notify(work_order_id)

      {:ok, token}
    end
  end

  defp store_heartbeat(item, run) do
    if Work.work_item_ended?(item),
      do: {:ok, current_run_for(item)},
      else: write(item, [heard: heard(run, now())], run)
  end

  defp park(item) do
    current_run = current_run_for(item)

    if Work.work_item_ended?(item),
      do: {:ok, current_run},
      else: write(item, [parked: parked(current_run.parked, current_run.run, now())], nil)
  end

  defp unpark(item) do
    if idle_for_budget?(item),
      do: {:ok, current_run_for(item)},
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

    {:ok, current_run_for(item)}
  end

  defp store_state(item, facts) do
    report = next_state(current_run_for(item).state, facts, now())

    run = if facts["run"], do: [run: facts["run"]], else: []

    write(item, [state: report] ++ run, facts["run"])
  end

  defp store_session(item, facts, output) do
    fields = [
      session: session(current_run_for(item).session, facts, now()),
      setup_output_ciphertext: encrypt_setup_output(output)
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

  def authenticate_runner_token(%AccessToken{} = token) do
    with {:ok, runner} <- RunnerPrincipal.from_principal(token.principal),
         {:ok, item} <- Work.fetch_work_item(runner.item_id),
         :ok <- check_lifetime(item) do
      {:ok, runner_scope(token, runner)}
    end
  end

  def refresh_runner_scope(%Scope{kind: :runner, subject_id: subject_id}, token) do
    case authenticate_runner_token(token) do
      {:ok, %Scope{subject_id: ^subject_id} = scope} -> {:ok, scope}
      {:ok, %Scope{}} -> {:error, :principal_mismatch}
      error -> error
    end
  end

  def refresh_runner_scope(%Scope{}, _token), do: {:error, :principal_mismatch}

  defp check_lifetime(item) do
    if within_lifetime?(item), do: :ok, else: {:error, :work_item_ended}
  end

  defp within_lifetime?(item) do
    case Map.values(Work.ended_work_items([item.id])) do
      [] -> true
      [nil] -> false
      [at] -> DateTime.before?(DateTime.utc_now(), DateTime.shift(at, hour: 1))
    end
  end

  defp runner_scope(token, runner) do
    %Scope{
      kind: :runner,
      subject_id: to_string(runner.item_id),
      token_id: token.id,
      principal: token.principal
    }
  end

  def setup_output(%CurrentRun{setup_output_ciphertext: nil}), do: nil

  def setup_output(%CurrentRun{setup_output_ciphertext: ciphertext}) do
    case Encryption.decrypt(ciphertext, @setup_output_salt) do
      {:ok, output} -> output
      :error -> nil
    end
  end

  defp encrypt_setup_output(nil), do: nil
  defp encrypt_setup_output(output), do: Encryption.encrypt(output, @setup_output_salt)

  def current_run_for(item),
    do:
      Repo.get(CurrentRun, item.id) || %CurrentRun{id: item.id, work_order_id: item.work_order_id}

  def current_runs(work_item_ids) do
    work_item_ids |> Queries.Runs.current_runs() |> Repo.all() |> Map.new(&{&1.id, &1})
  end

  def extension(item, identifier) do
    with {:ok, station} <- extension_station(item),
         {:ok, station_data} <- extension_declaration(station, identifier),
         {:ok, context} <- extension_context(item, station, current_run_for(item).run),
         {:ok, registration} <- Extensions.resolve(identifier) do
      {:ok, Map.merge(registration, %{context: context, station_data: station_data})}
    end
  end

  defp extension_station(%{station_id: station_id} = item) do
    case Revisions.station_launch_details([station_id]) do
      %{^station_id => station} ->
        if Work.work_item_ended?(item), do: {:error, :item_ended}, else: {:ok, station}

      _ ->
        {:error, :not_found}
    end
  end

  defp extension_declaration(station, identifier) do
    case Map.fetch(station.extensions, identifier) do
      :error -> {:error, :undeclared_extension}
      {:ok, _} = declared -> declared
    end
  end

  defp extension_context(item, station, run) do
    {:ok,
     %{
       "floor_id" => to_string(station.floor_id),
       "floor_name" => Map.fetch!(Floors.floor_names([station.floor_id]), station.floor_id),
       "revision_id" => to_string(station.revision_id),
       "revision_number" => station.revision_number,
       "station_id" => item.station_id,
       "station_name" => station.name,
       "work_order_id" => TypeID.uuid(item.work_order_id),
       "work_item_id" => TypeID.uuid(item.id),
       "run" => run
     }}
  end
end
