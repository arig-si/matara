defmodule Matara.Work.UseCases.Runners do
  @moduledoc """
  The runner of a Work Item: what it reports, its token, and what it reads
  about its own Work Item.

  The supplier of a Work Item reports its heartbeat and its session, parks
  itself and clears its parked mark, and reads the runner's view of it, its
  bootstrap and its wake. The runtime reports the heartbeats of every runner
  of a Floor and the actual state of every Work Item, lists the Runs of a
  Floor and mints runner tokens. An admin revokes a runner token. An owner or
  the customer retries the held runner of a Work Item. The supplier of a Work
  Item reads the extensions its Station declares.

  What runners report is kept in `work_item_runners`, one row per Work Item. A
  report reads the row, computes what to store from it, and writes it in one
  statement that inserts the row or updates it. That statement refuses a
  report of a Run earlier than the row's `run`. No lock is taken: two reports
  at the same instant may both compute from the same row, and the later write
  wins. It appends no event, except the reports of the actual state and of the
  session, which `Matara.Work.Runner` hears.

  A runner token names one Work Item and one Run. Revoking a token closes the
  waiting ApprovalRequests its Run raised. No lock is taken and no event is
  appended: a token minted at the instant its Work Item ends expires with the
  others, because the lifetime is checked each time it is used.
  """

  import Ecto.Query
  import Matara.Access.Scope, only: [is_admin: 1]

  alias Matara.{Floors, Input, Page, Repo, Revisions}
  alias Matara.Access.{AccessToken, Scope, Tokens}
  alias Matara.Work.{History, Ids, Queries, Runner, RunnerReport, RunnerStream}
  alias Matara.Work.{Text, UseCases, WorkItemState}
  alias Matara.Work.Views.{WorkItem, WorkItemRunner, WorkItemWanted, WorkOrder}
  alias Matara.Work.WorkOrder.Params

  @ended_states WorkItemState.ended_strings()

  @supplier_actions [
    :report_heartbeat,
    :park,
    :clear_parked,
    :report_session,
    :read_runner_view,
    :read_inbox,
    :read_extension
  ]
  @runtime_actions [:report_heartbeats, :report_actual, :list_runs, :mint_runner_token]
  @verbs %{
    report_heartbeat: "report a heartbeat for",
    park: "park the runner of",
    clear_parked: "clear the parked mark of",
    report_session: "report the session of",
    read_runner_view: "read the runner's view of",
    read_inbox: "read the inbox of",
    read_extension: "read the extensions of"
  }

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
    with :ok <- authorize(scope, :extension_for_runner),
         {:ok, item} <- Queries.WorkItems.find_item(work_item_id),
         :ok <- authorize(scope, :read_extension, item),
         do: Queries.Runners.extension(scope, item.id, identifier)
  end

  def report_heartbeat(scope, work_item_id, attrs) do
    with {:ok, item} <- authorize_runner(scope, :report_heartbeat, work_item_id),
         {:ok, run} <- RunnerReport.heartbeat(attrs),
         do: store_heartbeat(item, run)
  end

  def report_heartbeats(scope, floor_id, attrs) do
    with :ok <- authorize(scope, :report_heartbeats),
         {:ok, floor_id} <- existing_floor(floor_id),
         {:ok, beats} <- RunnerReport.heartbeats(attrs) do
      store_reported_heartbeats(floor_id, beats)
      {:ok, %{}}
    end
  end

  def list_runs(scope, floor_id, page) do
    with :ok <- authorize(scope, :list_runs),
         {:ok, floor_id} <- existing_floor(floor_id),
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
    with :ok <- authorize(scope, :report_actual),
         {:ok, item} <- Queries.WorkItems.find_item(work_item_id),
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
    with {:ok, params} <- Params.retry_runner(attrs),
         {:ok, item} <- Queries.WorkItems.find_item(work_item_id),
         :ok <- authorize(scope, :retry_runner, item) do
      {params, texts} =
        params
        |> Map.merge(%{
          work_order_id: item.work_order_id,
          retried_by_user_id: UseCases.WorkItems.user_id(scope),
          work_item_state: item.state,
          at: DateTime.utc_now()
        })
        |> Text.refer(item.work_order_id, [:reason])

      RunnerStream.execute(item.id, &Runner.retry(&1, params), [&Text.insert(&1, &2, texts)])
    end
  end

  def mint_runner_token(scope, work_item_id, attrs) do
    with :ok <- authorize(scope, :mint_runner_token),
         {:ok, item} <- Queries.WorkItems.find_item(work_item_id),
         {:ok, %{run: run}} <- Input.parse_input(attrs, run: :positive),
         do: mint(item, run)
  end

  def revoke_runner_token(scope, token) do
    case authorize(scope, :revoke_runner_token) do
      :ok -> revoke(token)
      {:error, :forbidden} -> {:error, :not_found}
    end
  end

  defp authorize_own_work_item(scope, action, work_item_id) do
    with {:ok, item} <- Queries.WorkItems.fetch(work_item_id),
         :ok <- authorize(scope, action, item),
         do: {:ok, item}
  end

  defp authorize_runner(scope, action, work_item_id) do
    with {:ok, item} <- Queries.WorkItems.find_item(work_item_id),
         :ok <- authorize(scope, action, item),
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
         wanted: WorkItemWanted.wanted(row.wanted),
         actual: row.actual,
         image: row.image
       }}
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

  defp mint(%{state: state} = item, _run) when state in @ended_states do
    {:error,
     {:rule,
      "Work Item #{item.id} is #{state}. You can only mint a runner token while it is " <>
        "in_handoff or pushed_back or in_work or paused or in_review."}}
  end

  defp mint(item, run),
    do: Tokens.insert(%AccessToken{kind: :runner, subject_id: TypeID.uuid(item.id), run: run})

  defp revoke(%AccessToken{kind: :runner} = token) do
    item_id = Queries.Runners.token_work_item_id(token)

    with true <- Repo.exists?(from item in WorkItem, where: item.id == ^item_id),
         {:ok, {deleted, closed}} <-
           Repo.transact(fn ->
             with {:ok, deleted} <- Tokens.delete(token.id),
                  do: {:ok, {deleted, UseCases.Approvals.close_run(item_id, token.run)}}
           end) do
      Tokens.notify_revoked(deleted.id)

      for work_order_id <- Enum.uniq(Enum.map(closed, & &1.work_order_id)),
          do: History.notify(work_order_id)

      {:ok, deleted}
    else
      _ -> {:error, :not_found}
    end
  end

  defp store_heartbeat(%{state: state} = item, _run) when state in @ended_states,
    do: {:ok, Queries.Runners.runner(item)}

  defp store_heartbeat(item, run),
    do: write(item, [heard: heard(run, now()), direct_heartbeat: true], run)

  defp store_reported_heartbeats(floor_id, beats) do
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

  defp now, do: DateTime.utc_now() |> DateTime.to_iso8601()

  defp authorize(%Scope{kind: :runtime}, action) when action in @runtime_actions, do: :ok
  defp authorize(scope, :revoke_runner_token) when is_admin(scope), do: :ok
  defp authorize(%Scope{kind: :runner}, :extension_for_runner), do: :ok
  defp authorize(_scope, _action), do: {:error, :forbidden}

  defp authorize(scope, action, item) when action in @supplier_actions do
    if UseCases.WorkItems.supplier?(item, scope),
      do: :ok,
      else: forbidden("Only the supplier of Work Item #{item.id} can #{@verbs[action]} it.")
  end

  defp authorize(%Scope{kind: :person, role: :owner}, :retry_runner, _item), do: :ok

  defp authorize(scope, :retry_runner, item) do
    if UseCases.WorkItems.customer?(item, scope),
      do: :ok,
      else:
        forbidden("Only an owner or the customer can retry the runner of Work Item #{item.id}.")
  end

  defp forbidden(message), do: {:error, {:forbidden, message}}
end
