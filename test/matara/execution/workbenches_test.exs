defmodule Matara.Execution.WorkbenchesTest do
  use Matara.DataCase, async: true

  import Matara.ExecutionFixtures

  import MataraWeb.ScriptedWorkbenchProvider,
    only: [offer: 3, workbench: 4]

  alias Matara.Access.Scope
  alias Matara.CrossContext
  alias Matara.Execution.AcpLinks
  alias Matara.Execution.Dispatcher
  alias Matara.Execution.Events.SessionClosed
  alias Matara.Execution.Workbenches
  alias MataraWeb.ScriptedWorkbenchProvider

  setup tags do
    setup_execution(timings: Map.get(tags, :timings, []))
  end

  defp connect(ctx, offers) do
    pid = ScriptedWorkbenchProvider.connect!(ctx.port, ctx.token, offers: offers)
    ScriptedWorkbenchProvider.script(pid, "workbench/create", {:ok, %{}})
    ScriptedWorkbenchProvider.script(pid, "workbench/destroy", {:ok, %{}})
    ScriptedWorkbenchProvider.script(pid, "agent/start", {:ok, %{}})

    ScriptedWorkbenchProvider.script(
      pid,
      "workbench/exec",
      {:ok, %{"exitCode" => 0, "stdout" => "", "stderr" => "", "truncated" => false}}
    )

    ScriptedWorkbenchProvider.script(pid, "agent/attach", {:ok, %{"lastReceived" => 0}})
    assert_receive {:workbench_provider, _, {:offers, _}}
    pid
  end

  test "a session waits for an offer that fits and is placed when one appears", ctx do
    id = session(ctx.provider, %{"gpu" => "nvidia"})
    Dispatcher.settle(ctx.options)

    pid = connect(ctx, [offer("plain", %{}, 1)])

    Dispatcher.settle(ctx.options)
    refute_received {:from_matara, "workbench/create", _}

    ScriptedWorkbenchProvider.script(
      pid,
      "offers/list",
      {:ok, %{"offers" => [offer("gpu", %{"gpu" => "nvidia"}, 1)]}}
    )

    ScriptedWorkbenchProvider.notify(pid, "offers/changed")
    assert_receive {:from_matara, "workbench/create", %{"workbenchId" => wb, "offer" => "gpu"}}

    assert [%{state: :creating, offer: "gpu"}] = workbenches()

    ScriptedWorkbenchProvider.notify(pid, "workbench/changed", %{
      "workbench" => workbench(wb, "gpu", "ready", "docker:1")
    })

    assert_receive {:from_matara, "agent/start",
                    %{"workbenchId" => ^wb, "harness" => "claude-code"}}

    assert [%{reference: "docker:1", state: :ready}] = workbenches()
    assert failure(id) == nil
  end

  test "a Workbench that fails is destroyed and closes the session", ctx do
    id = session(ctx.provider)
    pid = connect(ctx, [offer("a", %{}, 1)])
    assert_receive {:from_matara, "workbench/create", %{"workbenchId" => wb}}

    ScriptedWorkbenchProvider.notify(pid, "workbench/changed", %{
      "workbench" => Map.put(workbench(wb, "a", "failed", "r"), "message", "no disk")
    })

    assert_receive {:from_matara, "workbench/destroy", %{"workbenchId" => ^wb}}
    assert_receive {:execution_session, ^id, %SessionClosed{}}, 3_000
    assert {"workbench_failed", "no disk"} = failure(id)
    assert [] = workbenches()
  end

  @tag timings: [ready_after: 300]
  test "a Workbench that is not ready in time closes the session", ctx do
    id = session(ctx.provider)
    connect(ctx, [offer("a", %{}, 1)])

    assert_receive {:from_matara, "workbench/destroy", _}, 2_000
    assert_receive {:execution_session, ^id, %SessionClosed{}}, 3_000
    assert {"workbench_failed", _detail} = failure(id)
  end

  test "a Workbench gets a token of its principal, revoked when it is destroyed", ctx do
    id = session(ctx.provider)
    pid = connect(ctx, [offer("a", %{}, 1)])

    assert_receive {:from_matara, "workbench/create",
                    %{"workbenchId" => wb, "accessToken" => token}}

    %{principal: %{id: worker}} = fetch_session!(id)

    assert {:ok, %Scope{kind: :worker, subject_id: ^worker}} =
             CrossContext.authenticate_token(token)

    ScriptedWorkbenchProvider.notify(pid, "workbench/changed", %{
      "workbench" => workbench(wb, "a", "failed", "r")
    })

    assert_receive {:execution_session, ^id, {:workbench_destroyed, ^wb}}, 3_000
    assert {:error, _reason} = CrossContext.authenticate_token(token)
  end

  test "an agent that cannot be started destroys the Workbench and closes the session", ctx do
    id = session(ctx.provider)
    pid = connect(ctx, [offer("a", %{}, 1)])
    ScriptedWorkbenchProvider.script(pid, "agent/start", {:error, -32_003, "Unsupported Harness"})
    assert_receive {:from_matara, "workbench/create", %{"workbenchId" => wb}}

    ScriptedWorkbenchProvider.notify(pid, "workbench/changed", %{
      "workbench" => workbench(wb, "a", "ready", "r")
    })

    assert_receive {:from_matara, "workbench/destroy", %{"workbenchId" => ^wb}}
    assert_receive {:execution_session, ^id, %SessionClosed{}}, 3_000
    assert {"agent_start_failed", _detail} = failure(id)
  end

  test "an offer's capacity counts the Workbenches Execution holds", ctx do
    session(ctx.provider)
    session(ctx.provider)
    connect(ctx, [offer("a", %{}, 1)])

    assert_receive {:from_matara, "workbench/create", _}
    Dispatcher.settle(ctx.options)

    refute_received {:from_matara, "workbench/create", _}
  end

  test "deleting a Workbench deletes its ACP link and retransmission buffer", ctx do
    id = session(ctx.provider)
    wb = record_workbench(id, ctx.provider)

    AcpLinks.insert(wb)
    assert AcpLinks.fetch(wb)

    Workbenches.delete(id, Matara.Extensions.ConnectionManager)

    assert AcpLinks.fetch(wb) == nil
  end

  test "a record holds the longest offer and reference the wire allows", ctx do
    id = session(ctx.provider)

    assert {:ok, _} =
             Workbenches.insert(
               id: Matara.Ids.new_workbench_id(),
               session_id: TypeID.from_string!(id),
               provider_id: ctx.provider.id,
               offer: String.duplicate("o", 256),
               reference: String.duplicate("r", 1_000),
               state: :ready
             )
  end
end
