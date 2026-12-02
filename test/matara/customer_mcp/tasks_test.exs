defmodule Matara.CustomerMcp.TasksTest do
  use ExUnit.Case, async: false

  import Phoenix.ConnTest, only: [build_conn: 0, dispatch: 5, json_response: 2]
  import Plug.Conn, only: [get_resp_header: 2, put_req_header: 3]

  alias Ecto.Adapters.SQL.Sandbox
  alias Matara.{AcceptanceFixtures, Accounts, Floors, History, Repo, Work}
  alias Matara.Accounts.Scope
  alias Matara.CustomerMcp.{Store, Tasks, WaitSupervisor}
  alias Matara.Work.Approvals

  @endpoint MataraWeb.Endpoint
  @version "2026-07-28"
  @extension "io.modelcontextprotocol/tasks"
  @ttl_1s 86_401_000
  @ttl_default 86_700_000
  @moduletag :customer_mcp_runtime

  setup tags do
    unless tags[:committed] do
      owner = Sandbox.start_owner!(Repo, shared: true, isolation: "REPEATABLE READ")
      on_exit(fn -> Sandbox.stop_owner(owner) end)
    end

    # Real domain writes retain their ordinary timestamps. Tests requiring a precise
    # relationship to a deadline set the injected clock from the committed evidence.
    now = DateTime.utc_now()
    clock = start_supervised!({Agent, fn -> now end})
    previous = Application.fetch_env(:matara, WaitSupervisor)

    Application.put_env(:matara, WaitSupervisor,
      clock: fn -> Agent.get(clock, & &1) end,
      automatic: false,
      isolation: if(tags[:committed], do: :repeatable_read, else: :sandbox)
    )

    on_exit(fn ->
      case previous do
        {:ok, value} -> Application.put_env(:matara, WaitSupervisor, value)
        :error -> Application.delete_env(:matara, WaitSupervisor)
      end
    end)

    ctx = if tags[:committed], do: committed_fixture(), else: order_fixture()
    Map.merge(ctx, %{clock: clock, now: now})
  end

  @tag :committed
  @tag skip: System.get_env("MIX_TEST_PARTITION") in [nil, ""]
  test "a blocked worker cannot complete or renew after its lease expires", ctx do
    for timeout <- [1, 300] do
      admitted_at = clock_now(ctx)
      expires = DateTime.add(admitted_at, 10, :second)

      {id, claim} =
        unboxed(fn ->
          id =
            ctx.person.token
            |> wait(ctx.order, %{"timeout_seconds" => timeout})
            |> task_fields("task", "working", (86_400 + timeout) * 1_000)

          assert {:ok, claims} = Store.claim(admitted_at)
          {id, Enum.find(claims, &(&1.id == id))}
        end)

      advance_to(ctx, DateTime.add(expires, -1, :second))
      parent = self()

      locker =
        Task.async(fn ->
          unboxed(fn ->
            Repo.transact(fn ->
              Repo.query!(
                "SELECT id FROM customer_mcp_tasks WHERE id = $1::text::uuid FOR UPDATE",
                [
                  id
                ]
              )

              send(parent, {:row_locked, backend_pid()})
              receive do: (:release -> {:ok, :released})
            end)
          end)
        end)

      assert_receive {:row_locked, locker_backend}, 5_000

      worker =
        Task.async(fn ->
          unboxed(fn ->
            send(parent, {:worker_backend, backend_pid()})
            Tasks.recheck(claim, nil)
          end)
        end)

      assert_receive {:worker_backend, worker_backend}, 5_000
      await_backend_lock(worker_backend, locker_backend)
      advance_to(ctx, expires)
      send(locker.pid, :release)

      assert {:ok, :released} = Task.await(locker)
      assert {:ok, :stop} = Task.await(worker)

      unboxed(fn ->
        assert stored_status(id) == "working"
        assert %{lease_id: lease_id, lease_until: lease_until} = Repo.reload!(claim)
        assert lease_id == claim.lease_id
        assert lease_until == claim.lease_until
      end)
    end
  end

  @tag :committed
  @tag skip: System.get_env("MIX_TEST_PARTITION") in [nil, ""]
  test "committed receipts are visible across connections and concurrent admissions and cancels preserve active capacity",
       ctx do
    token = ctx.person.token
    order = ctx.order
    parent = self()

    # Hold the writer checkout after POST so the simultaneous read must use another backend.
    writer =
      Task.async(fn ->
        unboxed(fn ->
          receipt = wait(token, order)
          send(parent, {:receipt, backend_pid(), receipt})
          receive do: (:release -> :ok)
        end)
      end)

    assert_receive {:receipt, writer_backend, receipt}, 5_000
    id = task_fields(receipt, "task", "working", @ttl_default)

    unboxed(fn ->
      refute backend_pid() == writer_backend
      assert %{"id" => ^order} = rest_order(token, order)
      assert %{"status" => "working", "taskId" => ^id} = snapshot(token, id)
    end)

    send(writer.pid, :release)
    Task.await(writer)

    unboxed(fn ->
      for _ <- 1..14, do: wait(token, order)
    end)

    admissions = concurrent_requests(fn -> wait_request(token, order) end)
    assert [accepted, rejected] = Enum.sort_by(admissions, & &1.status)
    new_id = accepted |> rpc_result() |> task_fields("task", "working", @ttl_default)
    refute new_id == id
    assert_capacity_error(rejected, 2)

    concurrent_requests(fn -> assert_ack(token, "tasks/cancel", id) end)

    unboxed(fn ->
      assert count_tasks(ctx) == 16
      assert task_fields(snapshot(token, id), "complete", "cancelled", @ttl_default) == id
      replacement = wait(token, order)
      assert task_fields(replacement, "task", "working", @ttl_default) not in [id, new_id]
      assert count_tasks(ctx) == 17
    end)
  end

  test "an already actionable Question is committed with the receipt and survives answer and replay",
       ctx do
    token = ctx.person.token
    %{id: question_id, text: text} = ask(ctx)
    receipt = wait(token, ctx.order)
    id = task_fields(receipt, "task", "completed", @ttl_default)
    result = snapshot(token, id)
    assert task_fields(result, "complete", "completed", @ttl_default) == id

    assert_wait_result(ctx, result, "in_handoff", "needs_you", %{
      "kind" => "question",
      "question_id" => question_id,
      "work_item_id" => ctx.root,
      "text" => text
    })

    assert_ack(token, "tasks/update", id)

    assert {:ok, %{state: "answered"}} =
             Work.answer_question(ctx.person_scope, question_id, %{"answer" => "Use July."})

    assert_ack(token, "tasks/cancel", id)
    assert snapshot(token, id) == result
  end

  test "the supervised deadline completes without client polling and replay keeps the original timestamps",
       ctx do
    token = ctx.person.token
    receipt = wait(token, ctx.order, %{"timeout_seconds" => 1})
    id = task_fields(receipt, "task", "working", @ttl_1s)
    runtime = start_runtime()
    assert id in scan(runtime, ctx)

    advance_to(ctx, DateTime.add(ctx.now, 999_999, :microsecond))
    step(runtime, ctx, id)
    assert stored_status(id) == "working"

    advance_to(ctx, DateTime.add(ctx.now, 1, :second))
    step(runtime, ctx, id)
    assert stored_status(id) == "completed"

    result = snapshot(token, id)
    assert task_fields(result, "complete", "completed", @ttl_1s) == id
    assert result["createdAt"] == receipt["createdAt"]
    assert {:ok, updated_at, 0} = DateTime.from_iso8601(result["lastUpdatedAt"])
    assert DateTime.compare(updated_at, DateTime.add(ctx.now, 1, :second)) == :eq
    assert_wait_result(ctx, result, "in_handoff", "timeout", nil)

    advance_to(ctx, DateTime.add(ctx.now, 10, :second))
    assert snapshot(token, id) == result
  end

  test "a shared-readable order does not grant another Person get, update or cancel access",
       ctx do
    id = ctx.person.token |> wait(ctx.order) |> task_fields("task", "working", @ttl_default)
    assert %{"id" => order} = rest_order(ctx.owner.token, ctx.order)
    assert order == ctx.order
    assert_unknown_methods(ctx.owner.token, id)
    assert %{"status" => "working"} = snapshot(ctx.person.token, id)
  end

  test "replacement credentials collect or cancel the same Person's tasks and revoked creator stops active work",
       ctx do
    token = ctx.person.token
    first = token |> wait(ctx.order) |> task_fields("task", "working", @ttl_default)
    runtime = start_runtime()
    assert first in scan(runtime, ctx)
    second = token |> wait(ctx.order) |> task_fields("task", "working", @ttl_default)
    rotated = AcceptanceFixtures.person_token(ctx.user).token
    assert %{"status" => "working"} = snapshot(rotated, first)
    assert_ack(rotated, "tasks/cancel", second)
    assert %{"status" => "cancelled"} = snapshot(rotated, second)

    assert {:ok, _} = Accounts.revoke_token(ctx.owner_scope, ctx.person.id)
    assert task_request(token, "tasks/get", first).status == 401
    before = domain_snapshot(ctx)
    step(runtime, ctx, first)
    assert task_fields(snapshot(rotated, first), "complete", "cancelled", @ttl_default) == first
    assert domain_snapshot(ctx) == before
  end

  test "background evaluation refreshes creator role before classifying a review as needs_you",
       ctx do
    commit_root(ctx)

    id =
      ctx.person.token
      |> wait(ctx.order, %{"on" => ["needs_you"]})
      |> task_fields("task", "working", @ttl_default)

    runtime = start_runtime()
    assert id in scan(runtime, ctx)
    set_role(ctx, :viewer)
    return_root(ctx)
    step(runtime, ctx, id)
    assert stored_status(id) == "working"

    set_role(ctx, :member)
    step(runtime, ctx, id)

    assert_wait_result(ctx, snapshot(ctx.person.token, id), "in_review", "needs_you", %{
      "kind" => "review",
      "work_item_id" => ctx.root
    })
  end

  test "retained approval rechecks REST visibility even after the condition has closed", ctx do
    other = AcceptanceFixtures.person(:member)
    {order, root, runner} = submit_order(ctx, %{"customer_id" => other.id})
    delegated = %{ctx | order: order, root: root, runner: runner}
    request = approval(delegated)
    token = ctx.owner.token
    path = "/approval-requests/#{request.id}"
    assert %{"id" => approval_id, "state" => "waiting"} = rest_resource(token, path)
    id = token |> wait(order) |> task_fields("task", "completed", @ttl_default)
    frozen = snapshot(token, id)

    assert_wait_result(delegated, frozen, "in_handoff", "needs_you", %{
      "kind" => "approval_request",
      "approval_request_id" => approval_id,
      "work_item_id" => root
    })

    assert {:ok, %{state: "answered"}} =
             Work.answer_approval_request(ctx.owner_scope, approval_id, %{"action" => "reject"})

    assert %{"state" => "answered"} = rest_resource(token, path)
    assert snapshot(token, id) == frozen

    set_role(%{user: ctx.owner_scope.user}, :member)
    assert %{"id" => ^order} = rest_order(token, order)
    assert AcceptanceFixtures.request(token, :get, path).status == 404

    assert unknown_error(token, "tasks/get", id) ==
             unknown_error(token, "tasks/get", Ecto.UUID.generate())
  end

  test "cancellation and completion each win when committed first without changing domain state",
       ctx do
    token = ctx.person.token

    cancelling =
      token
      |> wait(ctx.order, %{"timeout_seconds" => 1})
      |> task_fields("task", "working", @ttl_1s)

    completing =
      token
      |> wait(ctx.order, %{"timeout_seconds" => 1})
      |> task_fields("task", "working", @ttl_1s)

    refute cancelling == completing
    runtime = start_runtime()
    assert Enum.sort(scan(runtime, ctx)) == Enum.sort([cancelling, completing])
    before = domain_snapshot(ctx)

    assert_ack(token, "tasks/cancel", cancelling)
    cancelled = snapshot(token, cancelling)
    assert task_fields(cancelled, "complete", "cancelled", @ttl_1s) == cancelling

    advance_to(ctx, DateTime.add(ctx.now, 1, :second))
    step(runtime, ctx, cancelling)
    step(runtime, ctx, completing)
    completed = snapshot(token, completing)
    assert_wait_result(ctx, completed, "in_handoff", "timeout", nil)
    assert_ack(token, "tasks/cancel", completing)
    assert_ack(token, "tasks/cancel", cancelling)
    assert snapshot(token, completing) == completed
    assert snapshot(token, cancelling) == cancelled
    assert domain_snapshot(ctx) == before
  end

  test "worker recovery catches a persisted exit and reentry after notification loss", ctx do
    commit_root(ctx)
    token = ctx.person.token

    id =
      token
      |> wait(ctx.order, %{"on" => ["state_change"]})
      |> task_fields("task", "working", @ttl_default)

    runtime = start_runtime()
    assert id in scan(runtime, ctx)
    worker = worker_pid(runtime, id)
    monitor = Process.monitor(worker)
    Process.exit(worker, :kill)
    assert_receive {:DOWN, ^monitor, :process, ^worker, :killed}, 5_000
    assert :ok = stop_supervised(WaitSupervisor)

    assert {:ok, _} =
             Work.act(ctx.person_scope, ctx.root, "amend", %{"reply" => "Use the new plan."})

    commit_root(ctx)
    assert {:ok, %{data: history}} = History.list_events(ctx.person_scope, ctx.order, %{})

    assert %{seq: seq, at: at} =
             Enum.find(history, &(&1.from_state == "in_work" and &1.to_state == "in_handoff"))

    recovered = start_runtime()
    advance_to(ctx, DateTime.add(ctx.now, 9, :second))
    assert scan(recovered, ctx) == []
    assert stored_status(id) == "working"

    advance_to(ctx, DateTime.add(at, 11, :second))
    assert id in scan(recovered, ctx)
    assert stored_status(id) == "completed"

    assert_wait_result(ctx, snapshot(token, id), "in_work", "state_change", %{
      "kind" => "left_in_work",
      "work_item_id" => ctx.root,
      "from_state" => "in_work",
      "to_state" => "in_handoff",
      "seq" => seq
    })
  end

  test "a stale worker cannot write after another claim has taken its lease", ctx do
    token = ctx.person.token

    id =
      token
      |> wait(ctx.order, %{"timeout_seconds" => 1})
      |> task_fields("task", "working", @ttl_1s)

    runtime = start_runtime()
    assert [^id] = scan(runtime, ctx)

    # Simulate a second node replacing an elapsed lease while the old worker is stalled.
    takeover = DateTime.add(ctx.now, 10, :second)
    advance_to(ctx, takeover)
    other_lease_end = DateTime.add(takeover, 10, :second)

    assert %{num_rows: 1} =
             Repo.query!(
               "UPDATE customer_mcp_tasks SET lease_id = gen_random_uuid(), lease_until = $2::text::timestamptz WHERE id = $1::text::uuid AND status = 'working'",
               [id, DateTime.to_iso8601(other_lease_end)]
             )

    step(runtime, ctx, id)
    assert stored_status(id) == "working"
    advance_to(ctx, other_lease_end)
    assert [^id] = scan(runtime, ctx)
    assert stored_status(id) == "completed"
    assert_wait_result(ctx, snapshot(token, id), "in_handoff", "timeout", nil)
  end

  test "a permanent evaluator SQL error freezes a sanitized failed task", ctx do
    {runtime, id} = faulted_evaluation(ctx, "22000")

    result = snapshot(ctx.person.token, id)
    assert result["status"] == "failed"
    assert result["error"] == %{"code" => -32603, "message" => "Internal error"}
    refute Map.has_key?(result, "result")

    step(runtime, ctx, id)
    assert snapshot(ctx.person.token, id) == result
  end

  test "a cancelled evaluator SQL statement can be retried after the deadline", ctx do
    {runtime, id} = faulted_evaluation(ctx, "57014")
    assert stored_status(id) == "working"

    step(runtime, ctx, id)
    assert_wait_result(ctx, snapshot(ctx.person.token, id), "in_handoff", "timeout", nil)
  end

  test "immediate completion can be admitted at the active-task limit", ctx do
    token = ctx.person.token

    for _ <- 1..16 do
      token |> wait(ctx.order) |> task_fields("task", "working", @ttl_default)
    end

    wait_request(token, ctx.order) |> assert_capacity_error(2)
    %{id: question_id} = ask(ctx)
    id = token |> wait(ctx.order) |> task_fields("task", "completed", @ttl_default)

    assert %{
             "result" => %{"structuredContent" => %{"signal" => %{"question_id" => ^question_id}}}
           } = snapshot(token, id)

    wait_request(token, ctx.order, %{"on" => ["trouble"]}) |> assert_capacity_error(2)
    assert count_tasks(ctx) == 17
  end

  test "at expiry all task RPCs return unknown before cleanup and the scanner removes only expired rows",
       ctx do
    token = ctx.person.token

    first =
      token
      |> wait(ctx.order, %{"timeout_seconds" => 1})
      |> task_fields("task", "working", @ttl_1s)

    second = token |> wait(ctx.order) |> task_fields("task", "working", @ttl_default)
    advance_to(ctx, DateTime.add(ctx.now, 86_400_999, :millisecond))
    assert %{"status" => "working"} = snapshot(token, first)

    advance_to(ctx, DateTime.add(ctx.now, 86_401, :second))
    assert_unknown_methods(token, first)
    assert stored_status(first) == "working"
    runtime = start_runtime()
    purge(runtime, ctx)
    assert stored_status(first) == nil
    assert %{"taskId" => ^second} = snapshot(token, second)
    assert %{"id" => order} = rest_order(token, ctx.order)
    assert order == ctx.order
  end

  test "claim and expiry scans each process at most 64 rows per batch", ctx do
    tokens =
      for _ <- 1..5, do: AcceptanceFixtures.person(:viewer) |> AcceptanceFixtures.person_token()

    ids =
      for %{token: token} <- tokens, _ <- 1..13 do
        token
        |> wait(ctx.order, %{"timeout_seconds" => 1})
        |> task_fields("task", "working", @ttl_1s)
      end

    runtime = start_runtime()
    advance_to(ctx, DateTime.add(ctx.now, 1, :second))
    first_batch = scan(runtime, ctx)
    assert length(first_batch) == 64
    assert [remaining] = ids -- first_batch
    assert stored_status(remaining) == "working"
    assert [^remaining] = scan(runtime, ctx)
    assert scan(runtime, ctx) == []
    assert Enum.all?(ids, &(stored_status(&1) == "completed"))

    advance_to(ctx, DateTime.add(ctx.now, 86_401, :second))
    purge(runtime, ctx)
    assert [_remaining] = Enum.filter(ids, &(stored_status(&1) == "completed"))
    purge(runtime, ctx)
    assert Enum.all?(ids, &(stored_status(&1) == nil))
  end

  test "recovery does not disclose an otherwise eligible Question created after cutoff", ctx do
    token = ctx.person.token
    advance_to(ctx, DateTime.add(ctx.now, -60, :second))

    id =
      token
      |> wait(ctx.order, %{"timeout_seconds" => 1})
      |> task_fields("task", "working", @ttl_1s)

    %{id: question_id} = ask(ctx)

    assert {:ok, %{data: [%{id: ^question_id, state: "open"}]}} =
             Work.list_questions(ctx.person_scope, ctx.order, %{"addressed_to" => "me"})

    advance_to(ctx, ctx.now)
    assert id in scan(start_runtime(), ctx)
    assert_wait_result(ctx, snapshot(token, id), "in_handoff", "timeout", nil)

    advance_to(ctx, DateTime.utc_now())
    fresh = token |> wait(ctx.order) |> task_fields("task", "completed", @ttl_default)

    assert %{
             "result" => %{"structuredContent" => %{"signal" => %{"question_id" => ^question_id}}}
           } =
             snapshot(token, fresh)
  end

  test "the Person tool limit is separate from the task RPC limit and resets at the minute boundary",
       ctx do
    minute = DateTime.truncate(ctx.now, :second) |> DateTime.add(-ctx.now.second, :second)
    advance_to(ctx, minute)
    token = ctx.person.token
    replacement = AcceptanceFixtures.person_token(ctx.user).token
    id = token |> wait(ctx.order) |> task_fields("task", "working", @ttl_default)

    for _ <- 1..119 do
      assert %{"resultType" => "complete"} =
               rpc_result(tool_request(token, "get_work_order", %{"work_order_id" => ctx.order}))
    end

    wait_request(replacement, ctx.order) |> assert_capacity_error(60)
    assert count_tasks(ctx) == 1

    for _ <- 1..600 do
      assert %{"taskId" => ^id, "status" => "working"} = snapshot(token, id)
    end

    task_request(replacement, "tasks/get", id) |> assert_capacity_error(60)

    assert %{"resultType" => "complete"} =
             rpc_result(
               tool_request(ctx.owner.token, "get_work_order", %{"work_order_id" => ctx.order})
             )

    advance_to(ctx, DateTime.add(minute, 60, :second))

    assert %{"taskId" => ^id} = snapshot(token, id)
    wait(token, ctx.order) |> task_fields("task", "working", @ttl_default)
  end

  test "retained terminal rows consume capacity until expiry even when cleanup is offline", ctx do
    token = ctx.person.token
    ask(ctx)

    for minute <- 0..4 do
      advance_to(ctx, DateTime.add(ctx.now, minute * 60, :second))
      # The first 32 will all expire together.
      count = if minute == 0, do: 32, else: 120

      for _ <- 1..count do
        task_fields(
          wait(token, ctx.order, %{"timeout_seconds" => 1}),
          "task",
          "completed",
          @ttl_1s
        )
      end
    end

    advance_to(ctx, DateTime.add(ctx.now, 300, :second))
    wait_request(token, ctx.order) |> assert_capacity_error(86_101)
    assert count_tasks(ctx) == 512

    advance_to(ctx, DateTime.add(ctx.now, 86_401, :second))
    wait(token, ctx.order) |> task_fields("task", "completed", @ttl_default)
    assert count_tasks(ctx) == 513
  end

  defp committed_fixture do
    {:ok, ctx} = unboxed(fn -> Repo.transact(fn -> {:ok, order_fixture()} end) end)
    on_exit(fn -> unboxed(fn -> delete_committed_fixture(ctx) end) end)

    ctx
  end

  defp delete_committed_fixture(ctx) do
    assert {:ok, :deleted} =
             Repo.transact(fn ->
               token_ids = [
                 ctx.person.id,
                 ctx.owner.id,
                 ctx.runtime_scope.token_id,
                 ctx.runner.token_id
               ]

               Repo.query!("DELETE FROM access_tokens WHERE id = ANY($1::text[]::uuid[])", [
                 token_ids
               ])

               # History must go first. Deleting the order cascades to its items and tasks.
               Repo.query!("DELETE FROM history_events WHERE order_id = $1::text::uuid", [
                 ctx.order
               ])

               Repo.query!("DELETE FROM work_orders WHERE id = $1::text::uuid", [ctx.order])
               Repo.query!("DELETE FROM floors WHERE id = $1::text::uuid", [ctx.floor.id])

               Repo.query!("DELETE FROM users WHERE id IN ($1::text::uuid, $2::text::uuid)", [
                 ctx.user.id,
                 ctx.owner_scope.subject_id
               ])

               {:ok, :deleted}
             end)
  end

  defp order_fixture do
    owner_user = AcceptanceFixtures.person(:owner)
    user = AcceptanceFixtures.person(:member)
    owner_scope = Scope.for_user(owner_user)

    assert {:ok, floor} =
             Floors.create_floor(owner_scope, %{"name" => "Runtime QA #{Ecto.UUID.generate()}"})

    revision = floor.default_revision_id
    assert {:ok, %{data: [group]}} = Floors.list_groups(owner_scope, revision, %{})

    assert {:ok, _} =
             Floors.create_station(owner_scope, revision, %{
               "group_id" => group.id,
               "name" => "build"
             })

    runtime_token = AcceptanceFixtures.runtime_fixture(owner_user)
    assert {:ok, runtime_scope} = Accounts.authenticate_token(runtime_token)
    person = AcceptanceFixtures.person_token(user)
    assert {:ok, person_scope} = Accounts.authenticate_token(person.token)

    ctx = %{
      user: user,
      person: person,
      person_scope: person_scope,
      floor: floor,
      owner: AcceptanceFixtures.person_token(owner_user),
      owner_scope: owner_scope,
      runtime_scope: runtime_scope
    }

    {order, root, runner} = submit_order(ctx)
    Map.merge(ctx, %{order: order, root: root, runner: runner})
  end

  defp submit_order(ctx, overrides \\ %{}) do
    attrs = %{
      "floor_id" => ctx.floor.id,
      "title" => "Customer delivery",
      "request" => "Prepare the report.",
      "budget_nano" => 100
    }

    assert {:ok, %{id: order, root_item_id: root}} =
             Work.submit_order(ctx.person_scope, Map.merge(attrs, overrides))

    assert {:ok, %{token: token}} =
             Accounts.mint_runner_token(ctx.runtime_scope, root, %{"run" => 1})

    assert {:ok, runner} = Accounts.authenticate_token(token)
    {order, root, runner}
  end

  defp commit_root(ctx) do
    assert {:ok, _} = Work.act(ctx.runner, ctx.root, "commit", %{"understanding" => "Ready."})
  end

  defp return_root(ctx) do
    assert {:ok, _} =
             Work.act(ctx.runner, ctx.root, "return", %{"result" => "The report is ready."})
  end

  defp ask(ctx) do
    assert {:ok, question} =
             Work.ask_question(ctx.runner, ctx.root, %{"text" => "Which month?", "wait" => false})

    question
  end

  defp approval(ctx) do
    assert {:ok, %{epoch: epoch}} = Approvals.get_session(ctx.runner, ctx.root, %{"run" => "0"})
    session = %{"run" => 0, "runner_session_id" => Ecto.UUID.generate()}

    assert {:ok, _} =
             Approvals.claim_session(
               ctx.runner,
               ctx.root,
               Map.put(session, "expected_epoch", epoch)
             )

    attrs =
      Map.merge(session, %{
        "request_id" => Ecto.UUID.generate(),
        "tool_name" => "record",
        "title" => "Write the report",
        "arguments" => ["July"],
        "offered_actions" => ["reject", "allow_once"]
      })

    assert {:ok, :created, request} = Approvals.raise_request(ctx.runner, ctx.root, attrs)
    request
  end

  defp set_role(ctx, role),
    do: ctx.user |> Repo.reload!() |> Ecto.Changeset.change(role: role) |> Repo.update!()

  defp rest_order(token, id), do: rest_resource(token, "/orders/#{id}")
  defp rest_resource(token, path), do: AcceptanceFixtures.resource(token, :get, path)

  defp domain_snapshot(ctx) do
    assert {:ok, item} = Work.get_item(ctx.owner_scope, ctx.root)
    assert {:ok, history} = History.list_events(ctx.owner_scope, ctx.order, %{})
    assert {:ok, questions} = Work.list_questions(ctx.owner_scope, ctx.order, %{})
    {rest_order(ctx.owner.token, ctx.order), item, history, questions}
  end

  defp wait(token, order, arguments \\ %{}),
    do: token |> wait_request(order, arguments) |> rpc_result()

  defp wait_request(token, order, arguments \\ %{}) do
    tool_request(token, "wait_on_work_order", Map.put(arguments, "work_order_id", order))
  end

  defp tool_request(token, name, arguments) do
    request(token, "tools/call", name, %{"name" => name, "arguments" => arguments})
  end

  defp snapshot(token, id), do: token |> task_request("tasks/get", id) |> rpc_result()

  defp task_request(token, method, id) do
    params = %{"taskId" => id}
    params = if method == "tasks/update", do: Map.put(params, "inputResponses", %{}), else: params
    request(token, method, id, params)
  end

  defp request(token, method, name, params) do
    meta = %{
      "io.modelcontextprotocol/protocolVersion" => @version,
      "io.modelcontextprotocol/clientCapabilities" => %{"extensions" => %{@extension => %{}}}
    }

    body = %{
      "jsonrpc" => "2.0",
      "id" => 17,
      "method" => method,
      "params" => Map.put(params, "_meta", meta)
    }

    build_conn()
    |> put_req_header("authorization", "Bearer #{token}")
    |> put_req_header("accept", "application/json, text/event-stream")
    |> put_req_header("content-type", "application/json")
    |> put_req_header("mcp-protocol-version", @version)
    |> put_req_header("mcp-method", method)
    |> put_req_header("mcp-name", name)
    |> dispatch(@endpoint, :post, "/mcp", JSON.encode!(body))
  end

  defp rpc_result(conn) do
    reply = json_response(conn, 200)
    assert %{"id" => 17, "jsonrpc" => "2.0", "result" => result} = reply
    refute Map.has_key?(reply, "error")

    assert %{
             "_meta" => %{
               "io.modelcontextprotocol/serverInfo" => %{"name" => "matara", "version" => version}
             }
           } = result

    assert is_binary(version) and version != ""
    result
  end

  # Matara's working, completed and cancelled variants of CreateTaskResult and
  # GetTaskResult (io.modelcontextprotocol/tasks, v0.2.3, schema/v2/schema.json).
  defp task_fields(result, type, status, ttl) do
    assert %{
             "resultType" => ^type,
             "status" => ^status,
             "taskId" => id,
             "ttlMs" => ^ttl,
             "createdAt" => created,
             "lastUpdatedAt" => updated
           } = result

    assert id =~ ~r/\A[\da-f]{8}-[\da-f]{4}-4[\da-f]{3}-[89ab][\da-f]{3}-[\da-f]{12}\z/i
    assert {:ok, created_at, 0} = DateTime.from_iso8601(created)
    assert {:ok, updated_at, 0} = DateTime.from_iso8601(updated)
    assert DateTime.compare(created_at, updated_at) in [:lt, :eq]
    refute Map.has_key?(result, "task")
    refute Map.has_key?(result, "error")
    refute Map.has_key?(result, "inputRequests")

    if status == "working", do: assert(result["pollIntervalMs"] == 2000)
    if type == "task" or status != "completed", do: refute(Map.has_key?(result, "result"))
    id
  end

  defp assert_wait_result(ctx, snapshot, state, reason, signal) do
    expected = %{
      "work_order_id" => ctx.order,
      "root_item_id" => ctx.root,
      "state" => state,
      "reason" => reason,
      "signal" => signal
    }

    assert %{
             "resultType" => "complete",
             "status" => "completed",
             "result" =>
               %{
                 "resultType" => "complete",
                 "structuredContent" => ^expected,
                 "content" => [%{"type" => "text", "text" => text}]
               } = tool_result
           } = snapshot

    refute tool_result["isError"] == true
    assert JSON.decode!(text) == expected
  end

  defp assert_ack(token, method, id) do
    result = token |> task_request(method, id) |> rpc_result()
    assert Map.delete(result, "_meta") == %{"resultType" => "complete"}
  end

  defp assert_unknown_methods(token, id) do
    unknown_id = Ecto.UUID.generate()

    for method <- ["tasks/get", "tasks/update", "tasks/cancel"] do
      assert unknown_error(token, method, id) == unknown_error(token, method, unknown_id)
    end
  end

  defp unknown_error(token, method, id) do
    assert %{
             "id" => 17,
             "jsonrpc" => "2.0",
             "error" => %{"code" => -32602, "message" => "Unknown task"} = error
           } =
             token |> task_request(method, id) |> json_response(400)

    error
  end

  defp assert_capacity_error(conn, retry_seconds) do
    assert %{"id" => 17, "jsonrpc" => "2.0", "error" => %{"code" => 429}} =
             json_response(conn, 429)

    assert [retry] = get_resp_header(conn, "retry-after")
    assert {seconds, ""} = Integer.parse(retry)
    assert seconds == retry_seconds
  end

  # SQL is limited to cases where RPC could obscure the condition under test
  # (e.g., a get that incorrectly drives work or expired rows still on disk).
  defp stored_status(id) do
    case Repo.query!("SELECT status FROM customer_mcp_tasks WHERE id = $1::text::uuid", [id]).rows do
      [[status]] -> status
      [] -> nil
    end
  end

  defp count_tasks(ctx) do
    assert [[count]] =
             Repo.query!(
               "SELECT count(*) FROM customer_mcp_tasks WHERE person_id = $1::text::uuid",
               [ctx.user.id]
             ).rows

    count
  end

  defp backend_pid do
    assert [[pid]] = Repo.query!("SELECT pg_backend_pid()").rows
    pid
  end

  defp await_backend_lock(worker, locker, stop_at \\ System.monotonic_time(:millisecond) + 2_000) do
    %{rows: [[blockers]]} =
      unboxed(fn -> Repo.query!("SELECT pg_blocking_pids($1::integer)", [worker]) end)

    unless locker in blockers do
      assert System.monotonic_time(:millisecond) < stop_at, "worker did not wait for the row lock"
      Process.sleep(10)
      await_backend_lock(worker, locker, stop_at)
    end
  end

  defp faulted_evaluation(ctx, sqlstate) do
    id =
      ctx.person.token
      |> wait(ctx.order, %{"timeout_seconds" => 1})
      |> task_fields("task", "working", @ttl_1s)

    runtime = start_runtime()
    assert [^id] = scan(runtime, ctx)
    advance_to(ctx, DateTime.add(ctx.now, 1, :second))

    # Only this Sandbox connection sees the view. The production evaluator still runs real SQL.
    Repo.query!("""
    CREATE FUNCTION pg_temp.evaluator_fault() RETURNS boolean LANGUAGE plpgsql AS $$
    BEGIN RAISE EXCEPTION USING ERRCODE = '#{sqlstate}', MESSAGE = 'private SQL failure'; END
    $$
    """)

    Repo.query!("""
    CREATE TEMP VIEW work_orders AS
    SELECT * FROM public.work_orders WHERE pg_temp.evaluator_fault()
    """)

    step(runtime, ctx, id)
    Repo.query!("DROP VIEW pg_temp.work_orders")
    {runtime, id}
  end

  defp concurrent_requests(request) do
    parent = self()

    callers =
      for _ <- 1..2 do
        Task.async(fn ->
          unboxed(fn ->
            send(parent, {:ready, self(), backend_pid()})
            receive do: (:request -> request.())
          end)
        end)
      end

    assert_receive {:ready, caller_a, backend_a}, 5_000
    assert_receive {:ready, caller_b, backend_b}, 5_000
    refute backend_a == backend_b
    send(caller_a, :request)
    send(caller_b, :request)
    Task.await_many(callers, 10_000)
  end

  defp unboxed(fun), do: Sandbox.unboxed_run(Repo, fun)

  defp advance_to(ctx, at), do: Agent.update(ctx.clock, fn _ -> at end)

  # Runtime integration seam. These calls enter the production supervised path
  # synchronously, with the same clock as admission, reads and rate checks.
  defp start_runtime, do: start_supervised!({WaitSupervisor, automatic: false})
  defp scan(runtime, ctx), do: apply(WaitSupervisor, :scan_once, [runtime, clock_now(ctx)])
  defp step(runtime, ctx, id), do: apply(WaitSupervisor, :recheck, [runtime, id, clock_now(ctx)])
  defp purge(runtime, ctx), do: apply(WaitSupervisor, :purge_once, [runtime, clock_now(ctx)])
  defp worker_pid(runtime, id), do: apply(WaitSupervisor, :worker_pid, [runtime, id])
  defp clock_now(ctx), do: Agent.get(ctx.clock, & &1)
end
