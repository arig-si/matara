defmodule Matara.ExecutionFixtures do
  @moduledoc false

  import ExUnit.Assertions
  import ExUnit.Callbacks, only: [start_supervised!: 1]
  import Matara.WorkbenchProvidersFixtures

  import Matara.WorkFixtures,
    only: [
      amend_work_item: 3,
      commit_work_item: 3,
      floor_fixture: 0,
      floor_fixture: 1,
      submit_work_order: 2
    ]

  import MataraWeb.ScriptedWorkbenchProvider, only: [offer: 3, workbench: 4]

  alias Matara.AcceptanceFixtures
  alias Matara.Access.Scope
  alias Matara.Accounts
  alias Matara.ByID
  alias Matara.Execution.Dispatcher
  alias Matara.Execution.ExtensionRequests
  alias Matara.Execution.TreeConfig
  alias Matara.Execution.WorkerScope
  alias Matara.Revisions
  alias Matara.Work
  alias Matara.WorkbenchProviders
  alias Matara.WorkSubscribers
  alias MataraWeb.ScriptedAgent
  alias MataraWeb.ScriptedWorkbenchProvider

  @owner %Scope{kind: :user, role: :owner}
  @ready_after to_timeout(second: 16)

  def crash(pid, owner_name) do
    log = ExUnit.CaptureLog.capture_log(fn -> GenServer.stop(pid, :boom) end)

    assert log =~ "terminating"
    assert log =~ to_string(owner_name)
    assert log =~ ":boom"
  end

  def work_item(provider, requires \\ %{}, settings \\ %{"model" => "m"}, opts \\ []) do
    floor =
      case opts[:floor_name] do
        nil -> floor_fixture()
        name -> floor_fixture(name)
      end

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
        },
        "setup" => opts[:setup],
        "extensions" => Keyword.get(opts, :extensions, %{})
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

    id = to_string(work_order.root_work_item_id)
    Matara.Execution.WorkItemEvents.subscribe(id)
    id
  end

  def grant(provider, floor_id) do
    {:ok, _} =
      WorkbenchProviders.update_workbench_provider(@owner, provider, %{
        floor_grants: [%{floor_id: floor_id}]
      })
  end

  def setup_execution(overrides \\ []) do
    options = unique_tree_config(Keyword.merge([callers: [self()]], overrides))

    start_supervised!(
      {Matara.Extensions.Supervisor,
       name: options.extensions,
       callers: [self()],
       handlers: %{
         "workbench/exec" => ExtensionRequests,
         "file/read" => ExtensionRequests,
         "file/upload" => ExtensionRequests,
         "file/write" => ExtensionRequests,
         "workItem/get" => ExtensionRequests
       }}
    )

    start_supervised!({Matara.Execution.Supervisor, options})

    port = ScriptedWorkbenchProvider.start_server!()

    provider =
      workbench_provider_fixture(@owner, %{name: "home-#{System.unique_integer([:positive])}"})

    {:ok, token} =
      WorkbenchProviders.create_workbench_provider_token(@owner, provider, %{"name" => "t"})

    WorkbenchProviders.subscribe_to_workbench_provider(provider.id)
    %{options: options, port: port, provider: provider, token: token}
  end

  defp unique_tree_config(overrides) do
    n = System.unique_integer([:positive])
    name = fn part -> :"execution_#{part}_#{n}" end

    names = [
      supervisor: name.(:supervisor),
      registry: name.(:registry),
      tasks: name.(:tasks),
      workers: name.(:workers),
      dispatcher: name.(:dispatcher),
      setup_drops: name.(:setup_drops),
      extensions: name.(:extensions)
    ]

    overrides =
      Keyword.update(overrides, :timings, [ready_after: @ready_after], fn timings ->
        Keyword.put_new(timings, :ready_after, @ready_after)
      end)

    TreeConfig.default(Keyword.merge(names, overrides))
  end

  def timesheet(work_item_id) do
    {:ok, item} = Work.fetch_work_item(work_item_id)
    {:ok, timesheet} = Matara.Execution.Timekeeping.fetch_or_create_timesheet(item)
    timesheet
  end

  def shutdown_dispatcher(options) do
    :sys.suspend(options.dispatcher)
    Supervisor.terminate_child(options.supervisor, Dispatcher)
  end

  def shutdown_workers(options) do
    wait_for_tasks(options, 100)

    for {_, pid, _, _} <- DynamicSupervisor.which_children(options.workers) do
      :sys.suspend(pid)
      DynamicSupervisor.terminate_child(options.workers, pid)
    end
  end

  defp wait_for_tasks(_options, 0), do: :ok

  defp wait_for_tasks(options, tries) do
    if Task.Supervisor.children(options.tasks) == [] do
      :ok
    else
      Process.sleep(20)
      wait_for_tasks(options, tries - 1)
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
        agent: agent,
        script: Map.merge(script_defaults(agent, opts), Keyword.get(opts, :script, %{}))
      )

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
      "workbench/exec" =>
        {:ok, %{"exitCode" => 0, "stdout" => "", "stderr" => "", "truncated" => false}},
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

  def amend_committed_work_item(id) do
    member = Accounts.scope_for_user(AcceptanceFixtures.user(:member))
    {:ok, _, _} = commit_work_item(WorkerScope.scope(id), id, %{"understanding" => "Do it."})

    {:ok, _, _} =
      amend_work_item(member, id, %{"request" => "Deliver two.", "reply" => "Two now."})

    WorkSubscribers.run(WorkSubscribers.all())
  end

  def blockers(id) do
    WorkSubscribers.run(WorkSubscribers.all())
    Work.get_work_item!(WorkerScope.scope(id), id).blockers
  end
end
