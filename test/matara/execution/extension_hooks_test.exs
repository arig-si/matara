defmodule Matara.Execution.ExtensionHooksTest do
  use Matara.DataCase, async: false

  import Matara.ExecutionEvents
  import Matara.ExecutionFixtures
  import MataraWeb.ScriptedWorkbenchProvider, only: [workbench: 4]

  alias Matara.AcceptanceFixtures
  alias Matara.Accounts
  alias Matara.Execution
  alias Matara.Execution.Dispatcher
  alias Matara.Execution.SetupDrops
  alias Matara.Execution.Workbenches
  alias Matara.Execution.WorkerScope
  alias Matara.Extensions
  alias Matara.Ids
  alias Matara.WorkSubscribers
  alias MataraWeb.ScriptedAgent
  alias MataraWeb.ScriptedExtension
  alias MataraWeb.ScriptedWorkbenchProvider

  @moduletag :capture_log

  @alpha "com.example.alpha"
  @beta "com.example.beta"

  setup tags do
    ctx = setup_execution(timings: Map.get(tags, :timings, []))
    Extensions.subscribe_to_faults(ctx.options.extensions)
    ctx
  end

  defp owner, do: Accounts.scope_for_user(AcceptanceFixtures.user(:owner))

  defp register(identifier) do
    url = ScriptedExtension.start!()

    {:ok, _} =
      Extensions.register(owner(), identifier, %{"title" => identifier, "websocket_url" => url})

    :ok
  end

  defp await_initialize(identifier) do
    assert_receive {:from_matara, socket,
                    %{
                      "method" => "initialize",
                      "params" => %{"extension" => %{"identifier" => ^identifier}}
                    } = request},
                   3_000

    unavailable = "Extension #{identifier} is unavailable"
    assert_receive {:extension_faults, [^unavailable]}, 3_000
    {socket, request}
  end

  defp extension(identifier, announce \\ %{}) do
    register(identifier)
    {socket, request} = await_initialize(identifier)
    answer(socket, request, announce)
    socket
  end

  defp answer(socket, request, announce),
    do:
      ScriptedExtension.answer_initialize(
        socket,
        request,
        Map.merge(%{"hooks" => ["workbench/prepare"]}, announce)
      )

  defp healthy(ctx, count, tries \\ 200) do
    case Extensions.healthy_connected(ctx.options.extensions) do
      {:ok, connected} when length(connected) == count ->
        ctx

      _not_yet ->
        if tries == 0, do: flunk("the Extensions did not become healthy")
        Process.sleep(10)
        healthy(ctx, count, tries - 1)
    end
  end

  defp place(ctx, opts \\ [], agent_opts \\ []) do
    id = work_item(ctx.provider, %{}, %{"model" => "m"}, opts)
    {agent, provider} = start_agent(ctx, agent_opts)
    Execution.ensure_work_item(id, ctx.options)
    %{id: id, agent: agent, provider: provider, wb: make_ready(provider)}
  end

  defp prepare_of(socket, wb) do
    assert_receive {:from_matara, ^socket,
                    %{
                      "method" => "workbench/prepare",
                      "params" => %{"workbenchId" => ^wb}
                    } = request},
                   3_000

    request
  end

  defp succeed(socket, %{"id" => id}),
    do: ScriptedExtension.push(socket, %{"jsonrpc" => "2.0", "id" => id, "result" => %{}})

  defp fail(socket, %{"id" => id}, message),
    do:
      ScriptedExtension.push(socket, %{
        "jsonrpc" => "2.0",
        "id" => id,
        "error" => %{"code" => -32_603, "message" => message}
      })

  defp destroyed(socket, wb),
    do:
      assert_receive(
        {:from_matara, ^socket,
         %{"method" => "workbench/destroyed", "params" => %{"workbenchId" => ^wb}}},
        3_000
      )

  defp assert_no_tasks(ctx, tries \\ 100) do
    case Task.Supervisor.children(ctx.options.tasks) do
      [] ->
        :ok

      _running ->
        if tries == 0, do: flunk("a task is still running")
        Process.sleep(10)
        assert_no_tasks(ctx, tries - 1)
    end
  end

  defp ready(provider, wb),
    do:
      ScriptedWorkbenchProvider.notify(provider, "workbench/changed", %{
        "workbench" => workbench(wb, "general", "ready", "r")
      })

  test "Extensions prepare the Workbench in dependency order before the Station's script", ctx do
    alpha = extension(@alpha, %{"dependsOn" => [@beta]})
    beta = extension(@beta)
    healthy(ctx, 2)

    run =
      place(ctx,
        floor_name: "Story Room",
        setup: "true\n",
        extensions: %{@beta => %{"repositories" => ["a/b"]}}
      )

    %{id: id, wb: wb} = run

    first = prepare_of(beta, wb)

    assert %{
             "workItemId" => ^id,
             "workOrderId" => "wo_" <> _,
             "floor" => %{"id" => "flr_" <> _, "name" => "Story Room"},
             "revision" => %{"id" => "rev_" <> _, "number" => 1},
             "station" => "lead",
             "harness" => "claude-code",
             "configuration" => %{"repositories" => ["a/b"]}
           } = first["params"]

    refute_receive {:from_matara, ^alpha, %{"method" => "workbench/prepare"}}, 100
    refute_received {:from_matara, "workbench/exec", %{"stdin" => "true\n"}}
    succeed(beta, first)

    second = prepare_of(alpha, wb)
    assert second["params"]["configuration"] == %{}
    refute_receive {:from_matara, "workbench/exec", %{"stdin" => "true\n"}}, 50
    succeed(alpha, second)

    assert_receive {:from_matara, "workbench/exec", %{"workbenchId" => ^wb, "stdin" => "true\n"}},
                   3_000

    assert_receive {:from_matara, "agent/start", _}, 3_000
  end

  test "an Extension may run commands in the Workbench before it answers", ctx do
    alpha = extension(@alpha)
    %{wb: wb} = place(healthy(ctx, 1))
    request = prepare_of(alpha, wb)

    ScriptedExtension.push(alpha, %{
      "jsonrpc" => "2.0",
      "id" => "x1",
      "method" => "workbench/exec",
      "params" => %{"workbenchId" => wb, "command" => ["true"]}
    })

    assert_receive {:from_matara, "workbench/exec", %{"timeoutMs" => 120_000}}, 3_000

    assert_receive {:from_matara, ^alpha, %{"id" => "x1", "result" => %{"exitCode" => 0}}},
                   3_000

    succeed(alpha, request)
    assert_receive {:from_matara, "agent/start", _}, 3_000
  end

  test "a failed Extension stops the chain and blocks the Work Item", ctx do
    alpha = extension(@alpha, %{"events" => ["workbench/destroyed"]})
    beta = extension(@beta)
    %{id: id, wb: wb} = place(healthy(ctx, 2), setup: "true\n")

    fail(alpha, prepare_of(alpha, wb), "no token")

    assert_receive {:execution_work_item, ^id, {:blocker_raised, "setup_failed"}}, 3_000
    assert_received {:from_matara, "workbench/destroy", %{"workbenchId" => ^wb}}
    refute_received {:from_matara, ^beta, %{"method" => "workbench/prepare"}}
    refute_received {:from_matara, "workbench/exec", %{"stdin" => "true\n"}}

    detail = "Setup failed at Extension #{@alpha}: no token"
    assert [%{detail: ^detail}] = blockers(id)
    destroyed(alpha, wb)
  end

  @tag timings: [prepare: 500]
  test "an Extension that never answers blocks the Work Item and is no longer waited for", ctx do
    alpha = extension(@alpha)
    %{id: id, wb: wb} = place(healthy(ctx, 1))
    prepare_of(alpha, wb)

    assert_receive {:execution_work_item, ^id, {:blocker_raised, "setup_failed"}}, 3_000
    detail = "Setup failed at Extension #{@alpha}: no answer within 60 minutes"
    assert [%{detail: ^detail}] = blockers(id)
    assert_no_tasks(ctx)
  end

  test "an Extension that drops during Setup gets a new Workbench and no Blocker", ctx do
    alpha = extension(@alpha)
    beta = extension(@beta, %{"hooks" => [], "events" => ["workbench/destroyed"]})
    %{id: id, wb: wb, provider: provider} = place(healthy(ctx, 2))
    prepare_of(alpha, wb)

    ScriptedWorkbenchProvider.script(provider, "workbench/destroy", {:hold, :destroy})
    ScriptedExtension.disconnect(alpha)

    assert_receive {:from_matara, "workbench/destroy", %{"workbenchId" => ^wb}}, 3_000
    {socket, request} = await_initialize(@alpha)
    ScriptedWorkbenchProvider.reply(provider, :destroy, {:ok, %{}})
    destroyed(beta, wb)
    assert_no_tasks(ctx)
    refute_receive {:from_matara, "workbench/create", _}, 200

    answer(socket, request, %{})
    assert_receive {:from_matara, "workbench/create", %{"workbenchId" => new}}, 5_000
    assert new != wb
    ready(provider, new)
    prepare_of(socket, new)
    assert blockers(id) == []
  end

  test "any Extension that drops during the Station's script restarts Setup", ctx do
    alpha = extension(@alpha)
    beta = extension(@beta, %{"hooks" => []})

    %{id: id, wb: wb} =
      place(healthy(ctx, 2), [setup: "true\n"],
        script: %{
          "workbench/exec" => fn
            %{"stdin" => "true\n"} ->
              :no_answer

            _git ->
              {:ok, %{"exitCode" => 0, "stdout" => "", "stderr" => "", "truncated" => false}}
          end
        }
      )

    succeed(alpha, prepare_of(alpha, wb))

    assert_receive {:from_matara, "workbench/exec", %{"workbenchId" => ^wb, "stdin" => "true\n"}},
                   3_000

    ScriptedExtension.disconnect(beta)

    assert_receive {:from_matara, "workbench/destroy", %{"workbenchId" => ^wb}}, 3_000
    {socket, request} = await_initialize(@beta)
    refute_receive {:from_matara, "workbench/create", _}, 200

    answer(socket, request, %{"hooks" => []})
    assert_receive {:from_matara, "workbench/create", %{"workbenchId" => new}}, 5_000
    assert new != wb
    assert blockers(id) == []
  end

  test "a provider that drops while an Extension prepares gets a new Workbench", ctx do
    alpha = extension(@alpha)
    %{id: id, wb: wb, provider: provider, agent: agent} = place(healthy(ctx, 1))
    prepare_of(alpha, wb)

    GenServer.stop(provider)
    new_provider = connect_agent(ctx, agent)

    assert_receive {:from_matara, "workbench/destroy", %{"workbenchId" => ^wb}}, 3_000
    assert_receive {:from_matara, "workbench/create", %{"workbenchId" => new}}, 5_000
    ready(new_provider, new)
    prepare_of(alpha, new)
    assert blockers(id) == []
  end

  test "a provider connection that is replaced while an Extension prepares starts Setup over",
       ctx do
    alpha = extension(@alpha)
    %{id: id, wb: wb, agent: agent} = place(healthy(ctx, 1))
    prepare_of(alpha, wb)

    new_provider = connect_agent(ctx, agent)

    assert_receive {:from_matara, "workbench/destroy", %{"workbenchId" => ^wb}}, 3_000
    assert_receive {:from_matara, "workbench/create", %{"workbenchId" => new}}, 5_000
    refute_received {:workbench_provider, _, :disconnected}
    ready(new_provider, new)
    prepare_of(alpha, new)
    assert blockers(id) == []
  end

  defp dropped(socket, wb) do
    prepare_of(socket, wb)
    ScriptedExtension.disconnect(socket)
  end

  defp next_workbench(provider, identifier, announce \\ %{}) do
    {socket, request} = await_initialize(identifier)
    answer(socket, request, announce)
    assert_receive {:from_matara, "workbench/create", %{"workbenchId" => wb}}, 5_000
    ready(provider, wb)
    {socket, wb}
  end

  test "an Extension that drops every time it prepares blocks the Work Item the third time",
       ctx do
    alpha = extension(@alpha)
    %{id: id, wb: wb, provider: provider} = place(healthy(ctx, 1))

    dropped(alpha, wb)
    {socket, wb} = next_workbench(provider, @alpha)
    dropped(socket, wb)
    {socket, wb} = next_workbench(provider, @alpha)
    assert blockers(id) == []
    dropped(socket, wb)

    assert_receive {:execution_work_item, ^id, {:blocker_raised, "setup_failed"}}, 5_000

    detail =
      "Setup failed at Extension #{@alpha}: " <>
        "its connection dropped 3 times while preparing the Workbench"

    assert [%{detail: ^detail}] = blockers(id)
    assert SetupDrops.add(ctx.options.setup_drops, id) == 1
  end

  test "other reasons to start over are not counted, and finishing Setup ends the count", ctx do
    alpha = extension(@alpha)
    beta = extension(@beta, %{"hooks" => []})
    %{id: id, wb: wb, provider: provider} = place(healthy(ctx, 2))
    assert SetupDrops.add(ctx.options.setup_drops, id) == 1
    prepare_of(alpha, wb)

    ScriptedExtension.disconnect(beta)

    {_beta, wb} = next_workbench(provider, @beta, %{"hooks" => []})
    request = prepare_of(alpha, wb)
    assert SetupDrops.add(ctx.options.setup_drops, id) == 2
    succeed(alpha, request)
    assert_receive {:from_matara, "agent/start", _}, 3_000
    assert SetupDrops.add(ctx.options.setup_drops, id) == 1
  end

  test "a Station that declares an Extension that is not registered is blocked", ctx do
    alpha = extension(@alpha)
    extension(@beta, %{"hooks" => []})
    ctx = healthy(ctx, 2)

    id =
      work_item(ctx.provider, %{}, %{"model" => "m"},
        setup: "true\n",
        extensions: %{@beta => %{}}
      )

    {:ok, _} = Extensions.delete_extension(owner(), Extensions.get_extension!(owner(), @beta))
    healthy(ctx, 1)

    {_agent, provider} = start_agent(ctx, [])
    Execution.ensure_work_item(id, ctx.options)
    wb = make_ready(provider)

    assert_receive {:execution_work_item, ^id, {:blocker_raised, "setup_failed"}}, 3_000

    detail =
      "Setup failed at Extension #{@beta}: the Station declares it, and it is not registered"

    assert [%{detail: ^detail}] = blockers(id)
    assert_received {:from_matara, "workbench/destroy", %{"workbenchId" => ^wb}}
    refute_received {:from_matara, "workbench/exec", %{"stdin" => "true\n"}}
    refute_received {:from_matara, ^alpha, %{"method" => "workbench/prepare"}}
  end

  test "a Station that declares a disabled Extension is blocked", ctx do
    alpha = extension(@alpha)
    extension(@beta, %{"hooks" => []})
    ctx = healthy(ctx, 2)

    id =
      work_item(ctx.provider, %{}, %{"model" => "m"},
        setup: "true\n",
        extensions: %{@beta => %{}}
      )

    beta = Extensions.get_extension!(owner(), @beta)
    {:ok, _} = Extensions.set_enabled(owner(), beta, %{"enabled" => false})
    healthy(ctx, 1)

    {_agent, provider} = start_agent(ctx, [])
    Execution.ensure_work_item(id, ctx.options)
    make_ready(provider)

    assert_receive {:execution_work_item, ^id, {:blocker_raised, "setup_failed"}}, 3_000

    detail = "Setup failed at Extension #{@beta}: the Station declares it, and it is disabled"

    assert [%{detail: ^detail}] = blockers(id)
    refute_received {:from_matara, ^alpha, %{"method" => "workbench/prepare"}}
  end

  test "a resumed Workbench waits for healthy Extensions before its Setup", ctx do
    register(@alpha)
    {socket, request} = await_initialize(@alpha)

    id = work_item(ctx.provider)
    wb = Ids.new_workbench_id()

    {:ok, _} =
      Workbenches.insert(
        id: wb,
        work_item_id: TypeID.from_string!(id),
        provider_id: ctx.provider.id,
        offer: "general",
        state: :ready
      )

    wb = to_string(wb)
    :ok = WorkerScope.assign(id)
    WorkSubscribers.run(WorkSubscribers.all())
    {:ok, agent} = ScriptedAgent.start_link(self(), [])

    connect_agent(ctx, agent,
      script: %{
        "workbench/list" => {:ok, %{"workbenches" => [workbench(wb, "general", "ready", "r")]}}
      }
    )

    Dispatcher.resync(ctx.options)

    assert_receive {:from_matara, "workbench/list", _}, 3_000
    refute_receive {:from_matara, "agent/start", _}, 200
    refute_received {:from_matara, ^socket, %{"method" => "workbench/prepare"}}

    answer(socket, request, %{})
    succeed(socket, prepare_of(socket, wb))
    assert_receive {:from_matara, "agent/start", _}, 3_000
  end

  test "Extensions that asked for it are told that a Workbench is destroyed", ctx do
    alpha = extension(@alpha, %{"hooks" => [], "events" => ["workbench/destroyed"]})
    beta = extension(@beta, %{"hooks" => []})
    %{id: id, wb: wb} = place(healthy(ctx, 2))
    assert_receive {:from_matara, "agent/start", _}, 3_000

    drain(id)
    member = Accounts.scope_for_user(AcceptanceFixtures.user(:member))
    Matara.WorkFixtures.cancel_work_item(member, id, %{})
    WorkSubscribers.run(WorkSubscribers.all())

    assert_receive {:from_matara, ^alpha,
                    %{
                      "method" => "workbench/destroyed",
                      "params" => %{"workbenchId" => ^wb}
                    } = notification},
                   5_000

    refute Map.has_key?(notification, "id")
    refute_receive {:from_matara, ^beta, %{"method" => "workbench/destroyed"}}, 100
  end

  describe "inference from an Extension" do
    defp place_with_inference(ctx) do
      harness = %{"model" => "gpt-6-luna", "inference" => @alpha}
      id = work_item(ctx.provider, %{}, harness, [])
      {_agent, provider} = start_agent(ctx, [])
      Execution.ensure_work_item(id, ctx.options)
      make_ready(provider)
      id
    end

    defp inference_asked_of(socket) do
      assert_receive {:from_matara, ^socket, %{"method" => "inference/get"} = request}, 3_000
      request
    end

    defp blocker(id) do
      assert_receive {:from_matara, "workbench/destroy", _params}, 3_000
      eventually_blocked(id, 100)
    end

    defp eventually_blocked(id, tries) do
      case blockers(id) do
        [] when tries > 0 ->
          Process.sleep(20)
          eventually_blocked(id, tries - 1)

        found ->
          found
      end
    end

    test "is asked for before the agent starts, and handed to its provider", ctx do
      socket = extension(@alpha, %{"hooks" => []})
      healthy(ctx, 1)
      id = place_with_inference(ctx)

      request = inference_asked_of(socket)
      assert request["params"] == %{"workItemId" => id, "model" => "gpt-6-luna"}

      result = %{
        "path" => "/v1",
        "api" => "responses",
        "key" => "k",
        "model" => %{"id" => "gpt-6-luna", "input" => 0.1, "contextWindow" => 272_000}
      }

      ScriptedExtension.push(socket, %{
        "jsonrpc" => "2.0",
        "id" => request["id"],
        "result" => result
      })

      assert_receive {:from_matara, "agent/start", %{"inference" => inference}}, 3_000
      assert inference == %{result | "path" => "/ext/#{@alpha}/v1"}
    end

    test "names an Extension that is not one of the Harness's settings", ctx do
      socket = extension(@alpha, %{"hooks" => []})
      healthy(ctx, 1)
      id = work_item(ctx.provider, %{}, %{"model" => "m", "inference" => @alpha}, [])
      {_agent, provider} = start_agent(ctx, [])
      Execution.ensure_work_item(id, ctx.options)
      make_ready(provider)
      request = inference_asked_of(socket)

      ScriptedExtension.push(socket, %{
        "jsonrpc" => "2.0",
        "id" => request["id"],
        "result" => %{
          "path" => "/v1",
          "api" => "responses",
          "key" => "k",
          "model" => %{"id" => "m"}
        }
      })

      assert_receive {:config_option, %{"configId" => "model", "value" => "m"}}, 3_000
      assert_receive {:prompt, _}, 3_000
      refute_received {:config_option, %{"configId" => "inference"}}
    end

    test "that is refused is a Blocker with the Extension's words", ctx do
      socket = extension(@alpha, %{"hooks" => []})
      healthy(ctx, 1)
      id = place_with_inference(ctx)
      fail(socket, inference_asked_of(socket), "Nobody is signed in.")

      assert [%{detail: detail}] = blocker(id)
      assert detail =~ "Nobody is signed in."
    end

    test "of an Extension that is not registered is a Blocker", ctx do
      id = place_with_inference(ctx)
      assert [%{detail: detail}] = blocker(id)
      assert detail =~ "it is not registered"
    end
  end
end
