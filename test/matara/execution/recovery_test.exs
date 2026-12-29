defmodule Matara.Execution.RecoveryTest do
  use Matara.DataCase, async: true

  import ExUnit.CaptureLog
  import Matara.ExecutionEvents
  import Matara.ExecutionFixtures
  import Matara.WorkbenchProvidersFixtures
  import MataraWeb.ScriptedWorkbenchProvider, only: [workbench: 4]

  alias Matara.Access.Scope
  alias Matara.Execution
  alias Matara.Execution.Dispatcher
  alias Matara.Execution.Workbenches
  alias Matara.Execution.WorkbenchLifecycle
  alias Matara.Execution.WorkerScope
  alias Matara.Ids
  alias Matara.WorkbenchProviders
  alias MataraWeb.ScriptedWorkbenchProvider

  @owner %Scope{kind: :user, role: :owner}

  setup tags do
    setup_execution(timings: Map.get(tags, :timings, []))
  end

  defp worker(ctx, id), do: WorkbenchLifecycle.whereis(ctx.options, id)

  defp running_agent(ctx, opts \\ []) do
    id = work_item(ctx.provider)
    {agent, provider} = start_agent(ctx, opts)
    Execution.ensure_work_item(id, ctx.options)
    wb = make_ready(provider)
    assert_receive {:from_matara, "agent/start", _}
    assert_receive {:from_matara, "agent/attach", _}
    assert_receive {:prompt, _}
    %{id: id, agent: agent, provider: provider, wb: wb}
  end

  defp record(provider, id, state \\ :ready) do
    wb = Ids.new_workbench_id()

    {:ok, _} =
      Workbenches.insert(
        id: wb,
        work_item_id: TypeID.from_string!(id),
        provider_id: provider.id,
        offer: "general",
        state: state
      )

    to_string(wb)
  end

  defp await(fun, tries \\ 100) do
    cond do
      fun.() -> :ok
      tries == 0 -> flunk("the condition did not hold")
      true -> Process.sleep(20) && await(fun, tries - 1)
    end
  end

  defp keep_reconnecting(ctx, id, wb, until) do
    receive do
      {:from_matara, "workbench/destroy", %{"workbenchId" => ^wb}} -> :ok
    after
      0 ->
        if System.monotonic_time(:millisecond) > until,
          do: flunk("the Workbench was never destroyed")

        with pid when is_pid(pid) <- worker(ctx, id) do
          send(pid, {:workbench_provider, ctx.provider.id, :connected})

          try do
            WorkbenchLifecycle.status(ctx.options, id)
          catch
            :exit, _ -> :ok
          end

          keep_reconnecting(ctx, id, wb, until)
        end
    end
  end

  defp failing(times, test, tag, result \\ %{}) do
    counter = :counters.new(1, [])

    fn _params ->
      :counters.add(counter, 1, 1)
      send(test, tag)

      if :counters.get(counter, 1) <= times,
        do: {:error, -32_603, "Internal error"},
        else: {:ok, result}
    end
  end

  test "a new Dispatcher adopts the WorkbenchLifecycles that exist and starts no second one",
       ctx do
    run = running_agent(ctx)
    old = worker(ctx, run.id)
    assert Registry.count(ctx.options.registry) == 1

    dispatcher = Process.whereis(ctx.options.dispatcher)
    crash(dispatcher, ctx.options.dispatcher)
    await(fn -> Process.whereis(ctx.options.dispatcher) not in [nil, dispatcher] end)
    Dispatcher.settle(ctx.options)

    assert worker(ctx, run.id) == old
    assert Registry.count(ctx.options.registry) == 1
    refute_received {:from_matara, "agent/start", _}
    refute_received {:from_matara, "workbench/destroy", _}
  end

  test "an WorkbenchLifecycle that crashes is replaced with a growing delay, not at once", ctx do
    run = running_agent(ctx)

    ScriptedWorkbenchProvider.script(
      run.provider,
      "workbench/list",
      {:ok, %{"workbenches" => [workbench(run.wb, "general", "ready", "r")]}}
    )

    for _round <- 1..3 do
      pid = worker(ctx, run.id)
      drain(run.id)
      crash(pid, run.id)
      await_replacement(run.id)
    end

    assert {count, _at} = :sys.get_state(ctx.options.dispatcher).failures[run.id]
    assert count >= 3
    await(fn -> worker(ctx, run.id) != nil end)
    assert {:ok, [_one]} = Execution.list_workbenches(@owner)
  end

  test "a Workbench that is destroyed fails over until the provider destroys it", ctx do
    id = work_item(ctx.provider)

    {_agent, provider} =
      start_agent(ctx, script: %{"workbench/destroy" => failing(2, self(), :destroy_tried)})

    Execution.ensure_work_item(id, ctx.options)
    wb = make_ready(provider)
    assert_receive {:from_matara, "agent/attach", _}
    assert_receive {:prompt, _}

    log =
      capture_log(fn ->
        ScriptedWorkbenchProvider.notify(provider, "agent/exited", %{"workbenchId" => wb})

        for _try <- 1..3, do: assert_receive(:destroy_tried, 1_000)
        assert_receive {:execution_work_item, ^id, {:blocker_raised, _}}, 3_000
      end)

    assert log =~ "Could not destroy Workbench #{wb}"
    assert {:ok, []} = Execution.list_workbenches(@owner)
    assert [%{reason: "agent_exited"}] = blockers(id)
  end

  test "a connection that is not there is waited out, not blocked on", ctx do
    idle = workbench_provider_fixture(@owner, %{name: "idle"})
    id = work_item([ctx.provider, idle])
    wb = record(idle, id, :creating)
    :ok = WorkerScope.assign(id)

    watch([:provider_request, :stop], %{work_item_id: id})

    {:ok, pid} =
      WorkbenchLifecycle.start(ctx.options, %{
        timesheet: timesheet(id),
        work_item_id: id,
        workbench_id: wb,
        provider_id: idle.id,
        offer: "general",
        inserted_at: DateTime.utc_now(),
        harness: "claude-code",
        settings: %{},
        inference: nil,
        resume: false
      })

    for _retry <- 1..3,
        do:
          assert_receive(
            {:telemetry, [:provider_request, :stop], _, %{kind: :create, result: :error}}
          )

    assert Process.alive?(pid)
    assert [] = blockers(id)

    {:ok, token} =
      WorkbenchProviders.create_workbench_provider_token(@owner, idle, %{"name" => "t"})

    WorkbenchProviders.subscribe_to_workbench_provider(idle.id)
    start_agent(%{ctx | provider: idle, token: token}, [])

    assert_receive {:from_matara, "workbench/create", %{"workbenchId" => ^wb}}, 2_000
  end

  test "a resume that gets an error from the provider is tried again", ctx do
    id = work_item(ctx.provider)
    wb = record(ctx.provider, id)
    :ok = WorkerScope.assign(id)
    Matara.WorkSubscribers.run(Matara.WorkSubscribers.all())

    flaky =
      failing(2, self(), :list_tried, %{"workbenches" => [workbench(wb, "general", "ready", "r")]})

    {_agent, _provider} = start_agent(ctx, script: %{"workbench/list" => flaky})

    Dispatcher.resync(ctx.options)
    assert_receive {:from_matara, "agent/start", %{"workbenchId" => ^wb}}, 2_000
  end

  test "a stale end of session and a stale timer change nothing", ctx do
    run = running_agent(ctx)
    pid = worker(ctx, run.id)

    stale = make_ref()

    log =
      capture_log(fn ->
        send(pid, {:session_ended, self(), :done})
        send(pid, {:ready_timeout, stale})
        assert {:ok, _status} = WorkbenchLifecycle.status(ctx.options, run.id)
      end)

    assert log =~ "Unexpected :info event {:session_ended, #{inspect(self())}, :done} in attached"
    assert log =~ "Unexpected :info event {:ready_timeout, #{inspect(stale)}} in attached"
    refute_received {:from_matara, "workbench/destroy", _}
    assert Process.alive?(pid)
  end

  @tag timings: [ready_after: 300]
  test "a provider that keeps reconnecting does not keep a Workbench from timing out", ctx do
    id = work_item(ctx.provider)

    {_agent, provider} = start_agent(ctx, [])
    Execution.ensure_work_item(id, ctx.options)
    assert_receive {:from_matara, "workbench/create", %{"workbenchId" => wb}}
    pid = worker(ctx, id)

    ScriptedWorkbenchProvider.script(
      provider,
      "workbench/list",
      {:ok, %{"workbenches" => [workbench(wb, "general", "creating", "r")]}}
    )

    assert Process.alive?(pid)
    keep_reconnecting(ctx, id, wb, System.monotonic_time(:millisecond) + 3_000)
    assert_receive {:execution_work_item, ^id, {:blocker_raised, _}}, 3_000
  end

  test "a Workbench is not cleanup_finished twice at once", ctx do
    test = self()

    {_agent, provider} =
      start_agent(ctx,
        script: %{
          "workbench/list" => fn _ ->
            send(test, :listing)
            {:hold, "listing"}
          end
        }
      )

    assert_receive :listing
    send(ctx.options.dispatcher, :tick)
    send(ctx.options.dispatcher, :tick)
    :sys.get_state(ctx.options.dispatcher)
    refute_received :listing
    ScriptedWorkbenchProvider.reply(provider, "listing", {:ok, %{"workbenches" => []}})
  end

  test "cleanup decides with the records of the moment it destroys", ctx do
    watch([:workbench_cleanup, :stop], %{provider_id: to_string(ctx.provider.id)})
    test = self()
    id = work_item(ctx.provider)
    stray = to_string(Ids.new_workbench_id())

    {_agent, provider} =
      start_agent(ctx,
        script: %{
          "workbench/list" => fn _ ->
            send(test, :listing)
            {:hold, "listing"}
          end
        }
      )

    assert_receive :listing

    {:ok, _} =
      Workbenches.insert(
        id: TypeID.from_string!(stray),
        work_item_id: TypeID.from_string!(id),
        provider_id: ctx.provider.id,
        offer: "general",
        state: :ready
      )

    ScriptedWorkbenchProvider.reply(
      provider,
      "listing",
      {:ok, %{"workbenches" => [workbench(stray, "general", "ready", "r")]}}
    )

    assert_receive {:telemetry, [:workbench_cleanup, :stop], _, _}, 3_000
    refute_received {:from_matara, "workbench/destroy", %{"workbenchId" => ^stray}}
  end

  test "a second record for one Work Item is refused, not raised", ctx do
    id = work_item(ctx.provider)
    record(ctx.provider, id)

    assert {:error, _changeset} =
             Workbenches.insert(
               id: Ids.new_workbench_id(),
               work_item_id: TypeID.from_string!(id),
               provider_id: ctx.provider.id,
               offer: "general",
               state: :creating
             )
  end
end
