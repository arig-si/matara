defmodule Matara.WorkbenchProviders.ProviderCallsTest do
  use Matara.DataCase, async: false

  import Matara.WorkbenchProvidersFixtures

  import MataraWeb.ScriptedWorkbenchProvider,
    only: [offer: 1, offer: 3, workbench: 2, workbench: 4]

  alias Matara.Access.Scope
  alias Matara.WorkbenchProviders
  alias Matara.WorkbenchProviders.Offer
  alias Matara.WorkbenchProviders.ProviderError
  alias Matara.WorkbenchProviders.Workbench
  alias MataraWeb.ScriptedWorkbenchProvider

  @owner %Scope{kind: :user, role: :owner}

  setup do
    port = ScriptedWorkbenchProvider.start_server!()
    provider = workbench_provider_fixture(@owner, %{name: "home"})

    {:ok, token} =
      WorkbenchProviders.create_workbench_provider_token(@owner, provider, %{"name" => "t"})

    WorkbenchProviders.subscribe_to_workbench_provider(provider.id)
    %{port: port, provider: provider, token: token, id: provider.id}
  end

  defp connect(ctx, opts \\ []) do
    pid = ScriptedWorkbenchProvider.connect!(ctx.port, ctx.token, opts)
    assert_receive {:workbench_provider, _, :connected}
    pid
  end

  describe "offers" do
    test "are asked for after initialize", ctx do
      connect(ctx, offers: [offer("general", %{"os" => "linux"}, 4)])

      assert_receive {:workbench_provider, _, {:offers, [offers]}}
      assert offers == %Offer{name: "general", labels: %{"os" => "linux"}, capacity: 4}
      assert {:ok, [^offers]} = WorkbenchProviders.list_offers(ctx.id)
      assert WorkbenchProviders.list_connected_offers() == %{ctx.id => [offers]}
    end

    test "are asked for again after offers/changed", ctx do
      provider = connect(ctx)
      assert_receive {:workbench_provider, _, {:offers, []}}

      ScriptedWorkbenchProvider.script(
        provider,
        "offers/list",
        {:ok, %{"offers" => [offer("a")]}}
      )

      ScriptedWorkbenchProvider.notify(provider, "offers/changed")

      assert_receive {:workbench_provider, _, {:offers, [%Offer{name: "a", capacity: 1}]}}
      assert {:ok, [%Offer{name: "a"}]} = WorkbenchProviders.list_offers(ctx.id)
    end

    test "a malformed offers answer keeps the old offers", ctx do
      provider = connect(ctx, offers: [offer("a")])
      assert_receive {:workbench_provider, _, {:offers, [_]}}

      ScriptedWorkbenchProvider.script(provider, "offers/list", {:ok, %{"offers" => [%{}]}})
      ScriptedWorkbenchProvider.notify(provider, "offers/changed")
      assert_receive {:from_matara, "offers/list", _}
      assert_receive {:from_matara, "offers/list", _}
      Process.sleep(50)

      assert {:ok, [%Offer{name: "a"}]} = WorkbenchProviders.list_offers(ctx.id)
    end

    test "a provider that is not connected has none", ctx do
      assert {:error, :not_connected} = WorkbenchProviders.list_offers(ctx.id)
      assert WorkbenchProviders.list_connected_offers() == %{}
    end
  end

  describe "calls" do
    test "workbench/create sends the Workbench and offer and returns :ok", ctx do
      provider = connect(ctx)
      ScriptedWorkbenchProvider.script(provider, "workbench/create", {:ok, %{}})

      assert :ok = WorkbenchProviders.create_workbench(ctx.id, "wb_1", "audio")

      assert_receive {:from_matara, "workbench/create",
                      %{"workbenchId" => "wb_1", "offer" => "audio"}}
    end

    test "workbench/list returns Workbenches", ctx do
      provider = connect(ctx)

      ScriptedWorkbenchProvider.script(
        provider,
        "workbench/list",
        {:ok,
         %{
           "workbenches" => [
             workbench("wb_1", "audio"),
             Map.put(workbench("wb_2", "audio", "failed", "r"), "message", "boom")
           ]
         }}
      )

      assert {:ok,
              [
                %Workbench{
                  id: "wb_1",
                  offer: "audio",
                  state: :ready,
                  reference: "ref",
                  message: nil
                },
                %Workbench{id: "wb_2", state: :failed, message: "boom"}
              ]} = WorkbenchProviders.list_workbenches(ctx.id)
    end

    test "workbench/destroy, agent/start and agent/attach", ctx do
      provider = connect(ctx)
      ScriptedWorkbenchProvider.script(provider, "workbench/destroy", {:ok, %{}})
      ScriptedWorkbenchProvider.script(provider, "agent/start", {:ok, %{}})

      ScriptedWorkbenchProvider.script(provider, "agent/attach", fn %{"lastReceived" => n} ->
        {:ok, %{"lastReceived" => n + 2}}
      end)

      assert :ok = WorkbenchProviders.destroy_workbench(ctx.id, "wb_1")
      assert :ok = WorkbenchProviders.start_agent(ctx.id, "wb_1", "claude-code")
      assert {:ok, 5} = WorkbenchProviders.attach_agent(ctx.id, "wb_1", 3)

      assert_receive {:from_matara, "workbench/destroy", %{"workbenchId" => "wb_1"}}

      assert_receive {:from_matara, "agent/start",
                      %{"workbenchId" => "wb_1", "harness" => "claude-code"}}

      assert_receive {:from_matara, "agent/attach",
                      %{"workbenchId" => "wb_1", "lastReceived" => 3}}
    end

    test "a provider's error comes back as it is", ctx do
      provider = connect(ctx)

      ScriptedWorkbenchProvider.script(
        provider,
        "workbench/create",
        {:error, -32_002, "No capacity"}
      )

      ScriptedWorkbenchProvider.script(
        provider,
        "agent/start",
        {:error, -32_003, "Unsupported Harness", %{"harness" => "x"}}
      )

      assert {:error, %ProviderError{code: -32_002, message: "No capacity", data: nil}} =
               WorkbenchProviders.create_workbench(ctx.id, "wb_1", "audio")

      assert {:error, %ProviderError{code: -32_003, data: %{"harness" => "x"}}} =
               WorkbenchProviders.start_agent(ctx.id, "wb_1", "x")
    end

    test "a provider that does not answer fails the call, and a late answer is ignored", ctx do
      provider = connect(ctx)
      ScriptedWorkbenchProvider.script(provider, "workbench/destroy", :no_answer)

      assert {:error, :timeout} =
               WorkbenchProviders.destroy_workbench(ctx.id, "wb_1", timeout: 100)

      ScriptedWorkbenchProvider.script(provider, "workbench/destroy", {:ok, %{}})
      assert :ok = WorkbenchProviders.destroy_workbench(ctx.id, "wb_1")
    end

    test "an answer that does not fit the method is an invalid response", ctx do
      provider = connect(ctx)
      ScriptedWorkbenchProvider.script(provider, "agent/attach", {:ok, %{}})

      ScriptedWorkbenchProvider.script(
        provider,
        "workbench/list",
        {:ok, %{"workbenches" => [%{}]}}
      )

      assert {:error, :invalid_response} = WorkbenchProviders.attach_agent(ctx.id, "wb_1", 0)
      assert {:error, :invalid_response} = WorkbenchProviders.list_workbenches(ctx.id)
    end

    test "a provider that is not connected cannot be called", ctx do
      assert {:error, :not_connected} = WorkbenchProviders.create_workbench(ctx.id, "wb_1", "a")

      assert {:error, :not_connected} =
               WorkbenchProviders.send_agent_message(ctx.id, "wb_1", 1, "{}")
    end

    test "a call in flight fails when the provider goes away", ctx do
      provider = connect(ctx)
      ScriptedWorkbenchProvider.script(provider, "workbench/destroy", :no_answer)

      task = Task.async(fn -> WorkbenchProviders.destroy_workbench(ctx.id, "wb_1") end)
      assert_receive {:from_matara, "workbench/destroy", _}
      GenServer.stop(provider)

      assert {:error, :not_connected} = Task.await(task)
    end
  end

  describe "agent/message" do
    test "reaches the provider as a notification", ctx do
      connect(ctx)

      assert :ok =
               WorkbenchProviders.send_agent_message(ctx.id, "wb_1", 7, ~s({"jsonrpc":"2.0"}))

      assert_receive {:from_matara, "agent/message",
                      %{"workbenchId" => "wb_1", "seq" => 7, "message" => ~s({"jsonrpc":"2.0"})}}
    end
  end

  describe "events" do
    test "what a provider says is published", ctx do
      provider = connect(ctx)
      id = ctx.id

      ScriptedWorkbenchProvider.notify(provider, "workbench/changed", %{
        "workbench" => workbench("wb_1", "audio", "ready", "docker:1")
      })

      assert_receive {:workbench_provider, ^id,
                      {:workbench_changed,
                       %Workbench{id: "wb_1", state: :ready, reference: "docker:1"}}}

      ScriptedWorkbenchProvider.notify(provider, "client/message", %{
        "workbenchId" => "wb_1",
        "seq" => 1,
        "message" => "{}"
      })

      assert_receive {:workbench_provider, ^id, {:client_message, "wb_1", 1, "{}"}}

      ScriptedWorkbenchProvider.notify(provider, "agent/exited", %{
        "workbenchId" => "wb_1",
        "exitCode" => 3
      })

      ScriptedWorkbenchProvider.notify(provider, "agent/exited", %{"workbenchId" => "wb_2"})

      assert_receive {:workbench_provider, ^id, {:agent_exited, "wb_1", 3}}
      assert_receive {:workbench_provider, ^id, {:agent_exited, "wb_2", nil}}
    end

    test "malformed notifications are ignored", ctx do
      provider = connect(ctx)

      for {method, params} <- [
            {"workbench/changed", %{"workbench" => %{"state" => "ready"}}},
            {"client/message", %{"workbenchId" => "wb_1", "seq" => 0, "message" => "{}"}},
            {"agent/exited", %{"workbenchId" => "wb_1", "exitCode" => "x"}},
            {"unknown", %{}}
          ] do
        ScriptedWorkbenchProvider.notify(provider, method, params)
      end

      ScriptedWorkbenchProvider.notify(provider, "client/message", %{
        "workbenchId" => "ok",
        "seq" => 1,
        "message" => "m"
      })

      assert_receive {:workbench_provider, _, {:client_message, "ok", 1, "m"}}
      refute_received {:workbench_provider, _, {:workbench_changed, _}}
      refute_received {:workbench_provider, _, {:agent_exited, _, _}}
    end

    test "connecting and disconnecting are published to one provider and to all", ctx do
      WorkbenchProviders.subscribe_to_workbench_providers()
      provider = connect(ctx)
      id = ctx.id

      GenServer.stop(provider)
      assert_receive {:workbench_provider, ^id, :disconnected}
      assert_receive {:workbench_provider, ^id, :disconnected}
    end

    test "a replaced connection does not publish a disconnect", ctx do
      first = connect(ctx)
      ref = Process.monitor(first)
      _second = ScriptedWorkbenchProvider.connect!(ctx.port, ctx.token)

      assert_receive {:DOWN, ^ref, _, _, _}
      assert_receive {:provider_closed, 4002}
      refute_received {:workbench_provider, _, :disconnected}
      assert WorkbenchProviders.get_workbench_provider!(@owner, ctx.id).connected
    end
  end
end
