defmodule Matara.Execution.EventsTest do
  use Matara.DataCase, async: true

  import Matara.ExecutionEvents, only: [watch: 2]
  import Matara.ExecutionFixtures

  alias Matara.EventStore
  alias Matara.Execution
  alias Matara.Execution.Dispatcher
  alias Matara.Execution.Events.CostReported
  alias Matara.Execution.Events.SessionBusy
  alias Matara.Execution.Events.SessionClosed
  alias Matara.Execution.Events.SessionIdle
  alias Matara.Execution.Events.SessionOpened
  alias Matara.Execution.Events.WorkbenchPlaced
  alias Matara.Execution.Events.WorkbenchWaitStarted
  alias Matara.Execution.SessionServer
  alias Matara.Execution.Workbench
  alias MataraWeb.ScriptedAgent

  setup do
    setup_execution()
  end

  test "a session, its Workbench and its agent are published from placement to destruction",
       ctx do
    id = session(ctx.provider)
    ids = %{session_id: id}
    watch([:workbench, :ready], ids)
    watch([:agent, :started], ids)
    watch([:prompt, :start], ids)
    watch([:prompt, :stop], ids)
    watch([:provider_request, :stop], ids)
    watch([:workbench, :destroyed], ids)

    {_agent, provider} = start_agent(ctx, cost: %{"amount" => 0.5, "currency" => "USD"})
    wb = make_ready(provider)

    assert_receive {:execution_session, ^id,
                    {:server_started, %{workbench_id: ^wb, recovered?: false}}}

    assert_receive {:execution_session, ^id, {:workbench_changed, %Workbench{state: :creating}}}
    assert_receive {:execution_session, ^id, {:workbench_changed, %Workbench{state: :ready}}}
    assert_receive {:execution_session, ^id, %SessionOpened{restarted: false}}
    assert_receive {:execution_session, ^id, %SessionBusy{prompted: true}}
    assert_receive {:execution_session, ^id, %CostReported{amount_nano: 500_000_000}}
    assert_receive {:execution_session, ^id, %SessionIdle{outcome: :done}}

    assert_receive {:telemetry, [:workbench, :ready], %{duration: ready}, %{workbench_id: ^wb}}
    assert ready >= 0

    assert_receive {:telemetry, [:agent, :started], %{duration: _},
                    %{mode: :fresh, provider_id: _}}

    assert_receive {:telemetry, [:prompt, :start], _,
                    %{prompt: 1, harness: "claude-code", model: "m"}}

    assert_receive {:telemetry, [:prompt, :stop], %{duration: _, cost_nano: 500_000_000},
                    %{prompt: 1, outcome: :ok, workbench_id: ^wb}}

    assert_receive {:telemetry, [:provider_request, :stop], %{duration: _},
                    %{kind: :create, result: :ok}}

    Execution.close_session(id)
    Matara.WorkSubscribers.run(Matara.WorkSubscribers.all())

    assert_receive {:execution_session, ^id, {:workbench_destroyed, ^wb}}, 3_000

    assert_receive {:telemetry, [:workbench, :destroyed], %{lifetime: _}, _meta}
    assert_receive {:execution_session, ^id, %SessionClosed{failure_reason: nil}}

    assert [
             WorkbenchWaitStarted,
             WorkbenchPlaced,
             SessionOpened,
             SessionBusy,
             CostReported,
             SessionIdle,
             SessionClosed
           ] = id |> recorded() |> Enum.map(& &1.__struct__) |> Enum.dedup()
  end

  test "asking again for a session changes nothing, and a principal has one at a time", ctx do
    id = session(nil, %{}, %{}, caller: false)
    session = fetch_session!(id)

    attrs = Map.take(session, [:id, :floor_id, :principal, :harness, :instructions])

    assert :ok = Execution.open_session(attrs)
    assert {:error, _taken} = Execution.open_session(%{attrs | id: Execution.new_session_id()})

    Execution.close_session(id)
    assert_receive {:execution_session, ^id, %SessionClosed{}}
    Dispatcher.settle(ctx.options)
    assert :ok = Execution.open_session(%{attrs | id: Execution.new_session_id()})
  end

  test "a prompt is refused as stale unless its sender heard the last event", ctx do
    id = session(ctx.provider, %{}, %{"model" => "m"}, caller: false)
    {_agent, provider} = start_agent(ctx, [])
    make_ready(provider)
    assert_receive {:execution_session, ^id, %SessionOpened{}}
    Dispatcher.settle(ctx.options)
    {:ok, _status} = SessionServer.status(ctx.options, id)
    version = length(recorded(id))

    assert {:error, :stale} = Execution.prompt_session(id, version - 1, "Too early")
    assert :ok = Execution.prompt_session(id, version, "Go")
    assert_receive {:prompt, [%{"text" => text}]}
    assert text =~ "Go"
    assert {:error, :stale} = Execution.prompt_session(id, version, "Go again")
  end

  test "a prompt accepted as the Harness starts to work by itself is delivered when it stops",
       ctx do
    id = session(ctx.provider, %{}, %{"model" => "m"}, caller: false)
    {agent, provider} = start_agent(ctx, [])
    make_ready(provider)
    assert_receive {:execution_session, ^id, %SessionOpened{}}
    {:ok, _status} = SessionServer.status(ctx.options, id)
    server = SessionServer.whereis(ctx.options, id)

    :sys.suspend(server)
    ScriptedAgent.report(agent, %{state: "running"})
    Process.sleep(50)
    assert :ok = Execution.prompt_session(id, length(recorded(id)), "Go")
    :sys.resume(server)

    assert_receive {:execution_session, ^id, %SessionBusy{prompted: false}}
    refute_receive {:prompt, _}, 50

    ScriptedAgent.report(agent, %{state: "idle", stopReason: "end_turn"})
    assert_receive {:prompt, [%{"text" => _}]}
    assert_receive {:execution_session, ^id, %SessionBusy{prompted: true}}
  end

  test "a prompt from before the session opened is dropped when it opens", ctx do
    id = session(ctx.provider, %{}, %{"model" => "m"}, caller: false)
    {_agent, provider} = start_agent(ctx, [])
    assert_receive {:execution_session, ^id, %WorkbenchPlaced{}}
    Dispatcher.settle(ctx.options)
    assert :ok = Execution.prompt_session(id, length(recorded(id)), "Too early")

    make_ready(provider)
    assert_receive {:execution_session, ^id, %SessionOpened{}}
    refute_receive {:prompt, _}, 50
    assert %{prompt: nil} = fetch_session!(id)
  end

  defp recorded(id) do
    {:ok, events} = EventStore.read(id)
    Enum.map(events, &Execution.decode_event/1)
  end
end
