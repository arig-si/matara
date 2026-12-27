defmodule Matara.ExecutionFixtures do
  @moduledoc false

  import ExUnit.Assertions
  import ExUnit.Callbacks, only: [start_supervised!: 1]
  import Matara.WorkbenchProvidersFixtures
  import Matara.WorkFixtures, only: [floor_fixture: 0]
  import MataraWeb.ScriptedWorkbenchProvider, only: [offer: 3, workbench: 4]

  alias Matara.Access.Principal
  alias Matara.Access.Scope
  alias Matara.Execution
  alias Matara.Execution.Dispatcher
  alias Matara.Execution.ExtensionRequests
  alias Matara.Execution.Session
  alias Matara.Execution.SessionEvents
  alias Matara.Execution.TreeConfig
  alias Matara.Execution.Workbench
  alias Matara.Execution.Workbenches
  alias Matara.Ids
  alias Matara.Repo
  alias Matara.ScriptedCaller
  alias Matara.WorkbenchProviders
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

  def workbench_fixture(work_item_id) do
    id = Execution.new_session_id()

    :ok =
      Execution.open_session(%{
        id: id,
        floor_id: Ids.new_floor_id(),
        principal: %Principal{kind: "worker", id: work_item_id},
        harness: "claude-code",
        instructions: "Do as you are asked."
      })

    record_workbench(to_string(id), %{id: Ids.new_workbench_provider_id()})
  end

  def session(provider, requires \\ %{}, settings \\ %{"model" => "m"}, opts \\ []) do
    floor = floor_fixture()
    for provider <- List.wrap(provider), do: grant(provider, floor.id)

    id = to_string(Execution.new_session_id())
    SessionEvents.subscribe(id)
    if Keyword.get(opts, :caller, true), do: start_supervised!({ScriptedCaller, {id, self()}})

    :ok =
      Execution.open_session(%{
        id: id,
        floor_id: floor.id,
        principal: %Principal{kind: "worker", id: to_string(Ids.new_work_item_id())},
        harness: "claude-code",
        settings: settings,
        requires: requires,
        instructions: "Do as you are asked.",
        setup: opts[:setup],
        env: Keyword.get(opts, :env, %{}),
        extensions: Keyword.get(opts, :extensions, %{}),
        context: Keyword.get(opts, :context, %{"topic" => "delivery"})
      })

    id
  end

  def fetch_session!(id), do: Repo.get!(Session, id)

  def failure(id) do
    case fetch_session!(id) do
      %{failure_reason: nil} -> nil
      session -> {session.failure_reason, session.failure_detail}
    end
  end

  def record_workbench(id, provider, state \\ :ready) do
    workbench_id = Ids.new_workbench_id()

    {:ok, _workbench} =
      Workbenches.insert(
        id: workbench_id,
        session_id: TypeID.from_string!(id),
        provider_id: provider.id,
        offer: "general",
        state: state
      )

    to_string(workbench_id)
  end

  def workbenches, do: Repo.all(Workbench)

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
         "file/write" => ExtensionRequests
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

    ScriptedWorkbenchProvider.notify(provider, "workbench/changed", %{
      "workbench" => workbench(wb, "general", "ready", "ref")
    })

    wb
  end
end
