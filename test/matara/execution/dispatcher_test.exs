defmodule Matara.Execution.DispatcherTest do
  use Matara.DataCase, async: true

  import Matara.ExecutionFixtures

  alias Matara.AcceptanceFixtures
  alias Matara.Accounts
  alias Matara.Execution
  alias Matara.Execution.Dispatcher
  alias Matara.Execution.Events.SessionClosed
  alias Matara.Execution.Events.WorkbenchWaitStarted
  alias Matara.Execution.SessionServer
  alias Matara.Extensions
  alias MataraWeb.ScriptedExtension

  setup do
    setup_execution()
  end

  test "no session starts while the Extensions are not healthy", ctx do
    owner = Accounts.scope_for_user(AcceptanceFixtures.user(:owner))
    {_agent, _provider} = start_agent(ctx, [])
    Extensions.subscribe_to_faults(ctx.options.extensions)
    url = ScriptedExtension.start!()

    {:ok, _} =
      Extensions.register(owner, "com.example.clone", %{
        "title" => "Clone",
        "websocket_url" => url
      })

    assert_receive {:from_matara, socket, %{"method" => "initialize"} = request}, 2_000
    id = session(ctx.provider)
    Dispatcher.settle(ctx.options)

    refute_received {:from_matara, "workbench/create", _}
    assert failure(id) == nil

    ScriptedExtension.answer_initialize(socket, request)

    assert_receive {:extension_faults, []}, 2_000
    assert_receive {:from_matara, "workbench/create", %{"workbenchId" => _}}, 1_000
  end

  test "an open session nobody told the Dispatcher of is placed by its next tick", ctx do
    id = session(ctx.provider)
    dispatcher = Process.whereis(ctx.options.dispatcher)
    :sys.replace_state(dispatcher, &%{&1 | waits: %{}})
    start_agent(ctx, [])
    Dispatcher.settle(ctx.options)
    refute_received {:from_matara, "workbench/create", _}

    send(dispatcher, :tick)

    assert_receive {:from_matara, "workbench/create", %{"workbenchId" => _}}, 1_000
    assert [%{session_id: placed}] = workbenches()
    assert to_string(placed) == id
  end

  test "a wait for a Workbench is told once for each reason", ctx do
    id = session(ctx.provider)
    Dispatcher.settle(ctx.options)

    assert_received {:execution_session, ^id, %WorkbenchWaitStarted{reason: reason}}
    assert reason == "no Workbench Provider offers a Workbench"

    send(ctx.options.dispatcher, :tick)
    Dispatcher.settle(ctx.options)
    refute_received {:execution_session, ^id, %WorkbenchWaitStarted{}}
  end

  test "a session closed before it has a Workbench is closed at once", ctx do
    id = session(ctx.provider)
    Execution.close_session(id)

    assert_receive {:execution_session, ^id, %SessionClosed{failure_reason: nil}}, 1_000
    assert {:error, :not_found} = Execution.fetch_open_session(id)
  end

  test "a session closed while Matara was down has its Workbench destroyed", ctx do
    id = session(ctx.provider)
    {_agent, provider} = start_agent(ctx, [])
    wb = make_ready(provider)
    assert_receive {:prompt, _}
    assert {:ok, %{state: :attached}} = SessionServer.status(ctx.options, id)

    shutdown_dispatcher(ctx.options)
    shutdown_workers(ctx.options)
    Execution.close_session(id)
    Supervisor.restart_child(ctx.options.supervisor, Dispatcher)

    assert_receive {:from_matara, "workbench/destroy", %{"workbenchId" => ^wb}}, 1_000
    assert_receive {:execution_session, ^id, {:workbench_destroyed, ^wb}}, 1_000
    assert [] = workbenches()
  end
end
