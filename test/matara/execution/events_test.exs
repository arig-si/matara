defmodule Matara.Execution.EventsTest do
  use Matara.DataCase, async: true

  import Matara.ExecutionEvents, only: [watch: 2]
  import Matara.ExecutionFixtures

  alias Matara.AcceptanceFixtures
  alias Matara.Access.Scope
  alias Matara.Accounts
  alias Matara.Execution
  alias Matara.Execution.Harness
  alias Matara.Execution.Workbench
  alias Matara.WorkFixtures

  setup do
    setup_execution()
  end

  test "a Work Item's Workbench and session are published from placement to destruction", ctx do
    id = work_item(ctx.provider)
    ids = %{work_item_id: id}
    watch([:workbench, :ready], ids)
    watch([:harness, :started], ids)
    watch([:prompt, :start], ids)
    watch([:prompt, :stop], ids)
    watch([:provider_request, :stop], ids)
    watch([:workbench, :destroyed], ids)
    watch([:blocker_raised], ids)

    {_agent, provider} = start_agent(ctx, cost: %{"amount" => 0.5, "currency" => "USD"})
    Execution.ensure_work_item(id, ctx.options)
    wb = make_ready(provider)

    assert_receive {:execution_work_item, ^id,
                    {:server_started, %{workbench_id: ^wb, recovered?: false}}}

    assert_receive {:execution_work_item, ^id, {:workbench_changed, %Workbench{state: :creating}}}
    assert_receive {:execution_work_item, ^id, {:workbench_changed, %Workbench{state: :ready}}}

    assert_receive {:execution_work_item, ^id,
                    {:harness_changed, %Harness{state: :idle, runs: 0, outcome: nil}}}

    assert_receive {:execution_work_item, ^id,
                    {:harness_changed, %Harness{state: :running, runs: 1}}}

    assert_receive {:execution_work_item, ^id, {:cost_reported, 500_000_000}}

    assert_receive {:execution_work_item, ^id,
                    {:harness_changed, %Harness{state: :idle, runs: 1, outcome: :done}}}

    assert_receive {:telemetry, [:workbench, :ready], %{duration: ready}, %{workbench_id: ^wb}}
    assert ready >= 0

    assert_receive {:telemetry, [:harness, :started], %{duration: _},
                    %{mode: :fresh, provider_id: _}}

    assert_receive {:telemetry, [:prompt, :start], _,
                    %{prompt: 1, harness: "claude-code", model: "m"}}

    assert_receive {:telemetry, [:prompt, :stop], %{duration: _, cost_nano: 500_000_000},
                    %{prompt: 1, outcome: :ok, workbench_id: ^wb}}

    assert_receive {:telemetry, [:provider_request, :stop], %{duration: _},
                    %{kind: :create, result: :ok}}

    member = Accounts.scope_for_user(AcceptanceFixtures.user(:member))
    WorkFixtures.cancel_work_item(member, id, %{})
    Matara.WorkSubscribers.run(Matara.WorkSubscribers.all())

    assert_receive {:execution_work_item, ^id, {:workbench_destroyed, ^wb}}, 3_000

    assert_receive {:telemetry, [:workbench, :destroyed], %{lifetime: _}, %{by: :worker}}
    refute_received {:execution_work_item, ^id, {:blocker_raised, _}}
  end

  test "only a user may subscribe to a Work Item", ctx do
    id = work_item(ctx.provider)
    assert {:error, :forbidden} = Execution.subscribe_work_item(%Scope{kind: :worker}, id)
    assert :ok = Execution.subscribe_work_item(%Scope{kind: :user, role: :owner}, id)
    assert :ok = Execution.unsubscribe_work_item(id)
  end
end
