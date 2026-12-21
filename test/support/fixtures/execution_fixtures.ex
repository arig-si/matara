defmodule Matara.ExecutionFixtures do
  @moduledoc false

  import ExUnit.Assertions
  import ExUnit.Callbacks, only: [on_exit: 1, start_supervised!: 1]
  import Matara.WorkbenchProvidersFixtures
  import Matara.WorkFixtures, only: [floor_fixture: 0, submit_work_order: 2]
  import MataraWeb.ScriptedWorkbenchProvider, only: [offer: 3, workbench: 4]

  alias Matara.AcceptanceFixtures
  alias Matara.Access.Scope
  alias Matara.Accounts
  alias Matara.ByID
  alias Matara.Execution.Dispatcher
  alias Matara.Execution.WorkerScope
  alias Matara.Execution.WorkerSupervisor
  alias Matara.Revisions
  alias Matara.Work
  alias Matara.WorkbenchProviders
  alias Matara.WorkSubscribers
  alias MataraWeb.ScriptedAgent
  alias MataraWeb.ScriptedWorkbenchProvider

  @owner %Scope{kind: :user, role: :owner}

  def work_item(provider, requires \\ %{}, settings \\ %{"model" => "m"}, opts \\ []) do
    floor = floor_fixture()
    owner = Accounts.scope_for_user(AcceptanceFixtures.user(:owner))
    member = Accounts.scope_for_user(AcceptanceFixtures.user(:member))
    {:ok, %{data: [station]}} = Revisions.list_stations(owner, floor.default_revision_id, %{})

    {:ok, _} =
      ByID.update_station(owner, station.id, %{
        "worker" => %{
          "llm" => %{
            "harness" => %{"claude-code" => settings},
            "workbench" => %{"requires" => requires}
          }
        }
      })

    for provider <- List.wrap(provider), do: grant(provider, floor.id)

    attrs = %{
      "floor_id" => floor.id,
      "title" => "Delivery",
      "request" => "Deliver",
      "supplying_station_id" => station.id,
      "budget_nano" => Keyword.get(opts, :budget, 1_000_000_000_000)
    }

    {:ok, work_order, _} =
      if opts[:project] == false,
        do: Work.submit_work_order(member, attrs),
        else: submit_work_order(member, attrs)

    to_string(work_order.root_work_item_id)
  end

  def grant(provider, floor_id) do
    {:ok, _} =
      WorkbenchProviders.update_workbench_provider(@owner, provider, %{
        floor_grants: [%{floor_id: floor_id}]
      })
  end

  def setup_execution do
    start_supervised!(Dispatcher)

    on_exit(&shutdown_workers/0)

    port = ScriptedWorkbenchProvider.start_server!()
    provider = workbench_provider_fixture(@owner, %{name: "home"})

    {:ok, token} =
      WorkbenchProviders.create_workbench_provider_token(@owner, provider, %{"name" => "t"})

    WorkbenchProviders.subscribe_to_workbench_provider(provider.id)
    %{port: port, provider: provider, token: token}
  end

  def shutdown_workers do
    wait_for_tasks(100)

    for supervisor <- [WorkerSupervisor, Matara.Execution.ConversationSupervisor],
        {_, pid, _, _} <- DynamicSupervisor.which_children(supervisor) do
      _ = :sys.get_state(pid)
      DynamicSupervisor.terminate_child(supervisor, pid)
    end
  end

  defp wait_for_tasks(0), do: :ok

  defp wait_for_tasks(tries) do
    if Task.Supervisor.children(Matara.Execution.TaskSupervisor) == [] do
      :ok
    else
      Process.sleep(20)
      wait_for_tasks(tries - 1)
    end
  end

  def start_agent(ctx, opts) do
    {:ok, agent} = ScriptedAgent.start_link(self(), opts)
    {agent, connect_agent(ctx, agent, opts)}
  end

  def connect_agent(ctx, agent, opts \\ []) do
    provider =
      ScriptedWorkbenchProvider.connect!(ctx.port, ctx.token,
        offers: [offer("general", %{}, 1)],
        owner: agent,
        script: Map.merge(script_defaults(agent, opts), Keyword.get(opts, :script, %{}))
      )

    ScriptedAgent.attach(agent, provider)
    assert_receive {:workbench_provider, _, {:offers, _}}
    provider
  end

  defp script_defaults(agent, opts) do
    %{
      "agent/stop" => fn _params ->
        ScriptedAgent.reset(agent)
        {:ok, %{}}
      end,
      "workbench/list" => {:ok, %{"workbenches" => []}},
      "workbench/create" => {:ok, %{}},
      "workbench/destroy" => {:ok, %{}},
      "agent/start" => {:ok, %{}},
      "agent/attach" =>
        Keyword.get(opts, :attach, fn %{"lastReceived" => last} ->
          {:ok, %{"lastReceived" => ScriptedAgent.attach_reply(agent, last)}}
        end)
    }
  end

  def make_ready(provider) do
    assert_receive {:from_matara, "workbench/create", %{"workbenchId" => wb}}
    WorkSubscribers.run(WorkSubscribers.all())

    ScriptedWorkbenchProvider.notify(provider, "workbench/changed", %{
      "workbench" => workbench(wb, "general", "ready", "ref")
    })

    wb
  end

  def blockers(id) do
    WorkSubscribers.run(WorkSubscribers.all())
    Work.get_work_item!(WorkerScope.scope(id), id).blockers
  end
end
