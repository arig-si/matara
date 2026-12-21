defmodule Matara.Execution.AgentTest do
  use Matara.DataCase, async: false

  import Matara.ExecutionFixtures
  import Matara.WorkbenchProvidersFixtures

  import MataraWeb.ScriptedWorkbenchProvider,
    only: [offer: 3, workbench: 4]

  alias Matara.AcceptanceFixtures
  alias Matara.Access.Scope
  alias Matara.Accounts
  alias Matara.Execution
  alias Matara.Execution.Dispatcher
  alias Matara.Execution.WorkerScope
  alias Matara.Execution.WorkerSupervisor
  alias Matara.Work
  alias Matara.WorkbenchProviders
  alias Matara.WorkFixtures
  alias Matara.WorkSubscribers
  alias MataraWeb.ScriptedAgent
  alias MataraWeb.ScriptedWorkbenchProvider

  @owner %Scope{kind: :user, role: :owner}

  setup do
    start_supervised!(Dispatcher)

    on_exit(fn ->
      for {_, pid, _, _} <-
            DynamicSupervisor.which_children(WorkerSupervisor),
          do: DynamicSupervisor.terminate_child(WorkerSupervisor, pid)
    end)

    port = ScriptedWorkbenchProvider.start_server!()
    provider = workbench_provider_fixture(@owner, %{name: "home"})

    {:ok, token} =
      WorkbenchProviders.create_workbench_provider_token(@owner, provider, %{"name" => "t"})

    WorkbenchProviders.subscribe_to_workbench_provider(provider.id)
    %{port: port, provider: provider, token: token}
  end

  defp start_agent(ctx, opts) do
    {:ok, agent} = ScriptedAgent.start_link(self(), opts)

    provider =
      ScriptedWorkbenchProvider.connect!(ctx.port, ctx.token,
        offers: [offer("general", %{}, 1)],
        owner: agent
      )

    ScriptedAgent.attach(agent, provider)
    ScriptedWorkbenchProvider.script(provider, "workbench/create", {:ok, %{}})
    ScriptedWorkbenchProvider.script(provider, "workbench/destroy", {:ok, %{}})
    ScriptedWorkbenchProvider.script(provider, "agent/start", {:ok, %{}})
    ScriptedWorkbenchProvider.script(provider, "agent/attach", {:ok, %{"lastReceived" => 0}})
    assert_receive {:workbench_provider, _, {:offers, _}}
    provider
  end

  defp make_ready(provider) do
    assert_receive {:from_matara, "workbench/create", %{"workbenchId" => wb}}
    WorkSubscribers.run(WorkSubscribers.all())

    ScriptedWorkbenchProvider.notify(provider, "workbench/changed", %{
      "workbench" => workbench(wb, "general", "ready", "ref")
    })

    wb
  end

  defp blockers(id) do
    WorkSubscribers.run(WorkSubscribers.all())
    Work.get_work_item!(WorkerScope.scope(id), id).blockers
  end

  test "an agent works through ACP, the Work Item MCP and its Turns until the Work Item ends",
       ctx do
    id = work_item(ctx.provider)

    provider =
      start_agent(ctx,
        tool_calls: [{"work_item", %{}}],
        cost: %{"amount" => 0.5, "currency" => "USD"}
      )

    Execution.ensure_work_item(id)
    wb = make_ready(provider)

    assert_receive {:from_matara, "agent/attach", %{"workbenchId" => ^wb, "lastReceived" => 0}}

    assert_receive {:session_new, %{"mcpServers" => [%{"type" => "acp", "name" => "matara"}]}}
    assert_receive {:config_option, %{"configId" => "model", "value" => "m"}}

    assert_receive {:prompt, [%{"text" => text}]}
    assert text =~ "You are the Station Worker"
    assert text =~ "Request:\nDeliver"

    assert_receive {:tool_result, %{"result" => %{"content" => [%{"text" => view}]}}}
    assert view =~ "Work Item #{id}"

    member = Accounts.scope_for_user(AcceptanceFixtures.user(:member))
    assert_receive {:from_matara, "agent/message", _}

    WorkFixtures.cancel_work_item(member, id, %{})
    assert_receive {:from_matara, "workbench/destroy", %{"workbenchId" => ^wb}}, 3_000

    assert [] = blockers(id)
    assert {:ok, []} = Execution.list_workbenches(@owner)
    {:ok, item} = Work.fetch_work_item(id)
    assert item.own_spend_nano == 500_000_000
  end

  test "a Harness that does not declare MCP over ACP raises a Blocker", ctx do
    id = work_item(ctx.provider)
    provider = start_agent(ctx, capabilities: %{})
    Execution.ensure_work_item(id)
    wb = make_ready(provider)

    assert_receive {:from_matara, "workbench/destroy", %{"workbenchId" => ^wb}}, 3_000
    Process.sleep(100)
    assert [%{reason: "harness_unsupported", detail: detail}] = blockers(id)
    assert detail =~ "cannot work with Matara"
  end

  test "an agent that exits raises a Blocker and its Workbench is destroyed", ctx do
    id = work_item(ctx.provider)
    provider = start_agent(ctx, [])
    Execution.ensure_work_item(id)
    wb = make_ready(provider)
    assert_receive {:from_matara, "agent/attach", _}

    ScriptedWorkbenchProvider.notify(provider, "agent/exited", %{
      "workbenchId" => wb,
      "exitCode" => 3
    })

    assert_receive {:from_matara, "workbench/destroy", %{"workbenchId" => ^wb}}
    Process.sleep(100)
    assert [%{reason: "agent_exited", detail: "The agent exited with code 3."}] = blockers(id)
  end

  test "a Work Item is placed only on a provider its Floor may use", ctx do
    id = work_item(nil)
    start_agent(ctx, [])
    Execution.ensure_work_item(id)
    Dispatcher.settle()

    assert {:ok, "no connected Workbench Provider is granted to the Floor"} =
             Execution.explain_wait(@owner, id)
  end
end
