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
      assert {:ok, [^offers]} = WorkbenchProviders.list_offers(@owner, ctx.id)
      assert WorkbenchProviders.list_connected_offers(@owner) == %{ctx.id => [offers]}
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
      assert {:ok, [%Offer{name: "a"}]} = WorkbenchProviders.list_offers(@owner, ctx.id)
    end

    test "a malformed offers answer keeps the old offers and is asked for again", ctx do
      provider = connect(ctx, offers: [offer("a")])
      assert_receive {:workbench_provider, _, {:offers, [_]}}

      ScriptedWorkbenchProvider.script(provider, "offers/list", {:ok, %{"offers" => [%{}]}})
      ScriptedWorkbenchProvider.notify(provider, "offers/changed")
      assert_receive {:from_matara, "offers/list", _}
      assert_receive {:from_matara, "offers/list", _}
      assert {:ok, [%Offer{name: "a"}]} = WorkbenchProviders.list_offers(@owner, ctx.id)

      ScriptedWorkbenchProvider.script(
        provider,
        "offers/list",
        {:ok, %{"offers" => [offer("b")]}}
      )

      assert_receive {:workbench_provider, _, {:offers, [%Offer{name: "b"}]}}, 1_000
    end

    test "offers are not known until the first answer", ctx do
      provider = connect(ctx, script: %{"offers/list" => {:hold, "first"}})
      assert_receive {:from_matara, "offers/list", _}

      assert {:error, :not_known_yet} = WorkbenchProviders.list_offers(@owner, ctx.id)
      assert WorkbenchProviders.list_connected_offers(@owner) == %{}

      ScriptedWorkbenchProvider.reply(provider, "first", {:ok, %{"offers" => [offer("a")]}})
      assert_receive {:workbench_provider, _, {:offers, [_]}}
      assert {:ok, [%Offer{name: "a"}]} = WorkbenchProviders.list_offers(@owner, ctx.id)
    end

    test "a failed answer is logged and asked for again", ctx do
      log =
        ExUnit.CaptureLog.capture_log(fn ->
          provider = connect(ctx, script: %{"offers/list" => {:error, -32_603, "Internal error"}})
          assert_receive {:from_matara, "offers/list", _}
          ScriptedWorkbenchProvider.script(provider, "offers/list", {:ok, %{"offers" => []}})
          assert_receive {:workbench_provider, _, {:offers, []}}, 1_000
        end)

      assert log =~ "Could not read the offers"
    end

    test "offers/changed while a read is in flight asks once more, not once each", ctx do
      provider = connect(ctx, script: %{"offers/list" => {:hold, "first"}})
      assert_receive {:from_matara, "offers/list", _}
      ScriptedWorkbenchProvider.script(provider, "workbench/destroy", {:ok, %{}})

      for _ <- 1..5, do: ScriptedWorkbenchProvider.notify(provider, "offers/changed")
      assert :ok = WorkbenchProviders.destroy_workbench(@owner, ctx.id, "wb_1")
      refute_received {:from_matara, "offers/list", _}

      ScriptedWorkbenchProvider.script(provider, "offers/list", {:ok, %{"offers" => []}})
      ScriptedWorkbenchProvider.reply(provider, "first", {:ok, %{"offers" => [offer("a")]}})

      assert_receive {:from_matara, "offers/list", _}
      assert_receive {:workbench_provider, _, {:offers, []}}
      refute_receive {:from_matara, "offers/list", _}, 200
    end

    test "offers over the limits are refused", ctx do
      labels = Map.new(1..51, &{"k#{&1}", "v"})

      provider =
        connect(ctx, script: %{"offers/list" => {:ok, %{"offers" => [offer("a", labels, 1)]}}})

      assert_receive {:from_matara, "offers/list", _}
      assert {:error, :not_known_yet} = WorkbenchProviders.list_offers(@owner, ctx.id)

      ScriptedWorkbenchProvider.script(
        provider,
        "offers/list",
        {:ok, %{"offers" => [offer("a")]}}
      )

      assert_receive {:workbench_provider, _, {:offers, [_]}}, 1_000
    end

    test "a provider that is not connected has none", ctx do
      assert {:error, :not_connected} = WorkbenchProviders.list_offers(@owner, ctx.id)
      assert WorkbenchProviders.list_connected_offers(@owner) == %{}
    end
  end

  describe "presence" do
    test "a restarted Presence watches the connected providers again", ctx do
      provider = connect(ctx, offers: [offer("general", %{}, 2)])
      assert_receive {:workbench_provider, _, {:offers, [_]}}

      old = Process.whereis(Matara.WorkbenchProviders.Presence)
      ref = Process.monitor(old)
      Process.exit(old, :kill)
      assert_receive {:DOWN, ^ref, :process, ^old, :killed}

      assert_receive {:workbench_provider, _, {:offers, [%Offer{name: "general"}]}}, 2_000
      assert %{} = WorkbenchProviders.list_connected_offers(@owner)

      GenServer.stop(provider)
      assert_receive {:workbench_provider, _, :disconnected}, 2_000
    end
  end

  describe "calls" do
    test "workbench/create sends the Workbench and offer and returns :ok", ctx do
      provider = connect(ctx)
      ScriptedWorkbenchProvider.script(provider, "workbench/create", {:ok, %{}})

      assert :ok = WorkbenchProviders.create_workbench(@owner, ctx.id, "wb_1", "audio")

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
              ]} = WorkbenchProviders.list_workbenches(@owner, ctx.id)
    end

    test "a request started without waiting is answered by a message", ctx do
      provider = connect(ctx)
      ScriptedWorkbenchProvider.script(provider, "workbench/create", {:ok, %{}})

      assert {:ok, ref} =
               WorkbenchProviders.start_request(
                 @owner,
                 ctx.id,
                 {:create_workbench, "wb_1", "audio"}
               )

      assert_receive {^ref, :ok}
    end

    test "a request cannot be started for a provider that is not connected", ctx do
      assert {:error, :not_connected} =
               WorkbenchProviders.start_request(@owner, ctx.id, :list_workbenches)
    end

    test "workbench/destroy, agent/start and agent/attach", ctx do
      provider = connect(ctx)
      ScriptedWorkbenchProvider.script(provider, "workbench/destroy", {:ok, %{}})
      ScriptedWorkbenchProvider.script(provider, "agent/start", {:ok, %{}})

      ScriptedWorkbenchProvider.script(provider, "agent/attach", fn %{"lastReceived" => n} ->
        {:ok, %{"lastReceived" => n + 2}}
      end)

      assert :ok = WorkbenchProviders.destroy_workbench(@owner, ctx.id, "wb_1")
      assert :ok = WorkbenchProviders.start_agent(@owner, ctx.id, "wb_1", "claude-code")
      assert {:ok, 5} = WorkbenchProviders.attach_agent(@owner, ctx.id, "wb_1", 3)

      ScriptedWorkbenchProvider.script(provider, "agent/stop", {:ok, %{}})
      assert :ok = WorkbenchProviders.stop_agent(@owner, ctx.id, "wb_1")
      assert_receive {:from_matara, "agent/stop", %{"workbenchId" => "wb_1"}}

      ScriptedWorkbenchProvider.script(
        provider,
        "agent/stop",
        {:error, -32_004, "Unknown Workbench"}
      )

      assert {:error, %{code: -32_004}} = WorkbenchProviders.stop_agent(@owner, ctx.id, "wb_2")

      assert_receive {:from_matara, "workbench/destroy", %{"workbenchId" => "wb_1"}}

      assert_receive {:from_matara, "agent/start",
                      %{"workbenchId" => "wb_1", "harness" => "claude-code"}}

      assert_receive {:from_matara, "agent/attach",
                      %{"workbenchId" => "wb_1", "lastReceived" => 3}}
    end

    test "what a provider's error carries is bounded", ctx do
      provider = connect(ctx)

      ScriptedWorkbenchProvider.script(
        provider,
        "workbench/create",
        {:error, -32_001, String.duplicate("m", 5_000), %{"big" => String.duplicate("d", 5_000)}}
      )

      assert {:error, %ProviderError{message: message, data: nil}} =
               WorkbenchProviders.create_workbench(@owner, ctx.id, "wb_1", "audio")

      assert String.length(message) == 1_000
    end

    test "a Workbench's message is bounded and its reference is limited", ctx do
      provider = connect(ctx)

      long =
        "wb_1"
        |> workbench("a")
        |> Map.put("state", "failed")
        |> Map.put("message", String.duplicate("m", 5_000))

      huge = workbench("wb_2", "a", "ready", String.duplicate("r", 1_001))

      ScriptedWorkbenchProvider.script(
        provider,
        "workbench/list",
        {:ok, %{"workbenches" => [long]}}
      )

      assert {:ok, [%Workbench{message: message}]} =
               WorkbenchProviders.list_workbenches(@owner, ctx.id)

      assert String.length(message) == 4_000

      ScriptedWorkbenchProvider.script(
        provider,
        "workbench/list",
        {:ok, %{"workbenches" => [huge]}}
      )

      assert {:error, :invalid_response} = WorkbenchProviders.list_workbenches(@owner, ctx.id)
    end

    test "calls that cannot be sent do not crash the connection", ctx do
      provider = connect(ctx)
      ScriptedWorkbenchProvider.script(provider, "workbench/create", {:ok, %{}})

      assert {:error, :invalid_request} =
               WorkbenchProviders.create_workbench(@owner, ctx.id, <<255>>, "audio")

      assert :ok =
               WorkbenchProviders.create_workbench(@owner, ctx.id, "wb_1", "audio",
                 timeout: :infinity
               )

      assert :ok = WorkbenchProviders.send_agent_message(@owner, ctx.id, "wb_1", 1, <<255>>)

      ScriptedWorkbenchProvider.script(provider, "workbench/list", {:ok, %{"workbenches" => []}})
      assert {:ok, []} = WorkbenchProviders.list_workbenches(@owner, ctx.id)
      refute_received {:from_matara, "agent/message", _}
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
               WorkbenchProviders.create_workbench(@owner, ctx.id, "wb_1", "audio")

      assert {:error, %ProviderError{code: -32_003, data: %{"harness" => "x"}}} =
               WorkbenchProviders.start_agent(@owner, ctx.id, "wb_1", "x")
    end

    test "a provider that does not answer fails the call, and a late answer is ignored", ctx do
      provider = connect(ctx)
      ScriptedWorkbenchProvider.script(provider, "workbench/destroy", :no_answer)

      assert {:error, :timeout} =
               WorkbenchProviders.destroy_workbench(@owner, ctx.id, "wb_1", timeout: 100)

      ScriptedWorkbenchProvider.script(provider, "workbench/destroy", {:ok, %{}})
      assert :ok = WorkbenchProviders.destroy_workbench(@owner, ctx.id, "wb_1")
    end

    test "a late answer does not reach the caller's mailbox", ctx do
      provider = connect(ctx)
      ScriptedWorkbenchProvider.script(provider, "workbench/destroy", {:hold, "late"})

      assert {:error, :timeout} =
               WorkbenchProviders.destroy_workbench(@owner, ctx.id, "wb_1", timeout: 100)

      ScriptedWorkbenchProvider.reply(provider, "late", {:ok, %{}})
      ScriptedWorkbenchProvider.script(provider, "workbench/list", {:ok, %{"workbenches" => []}})
      assert {:ok, []} = WorkbenchProviders.list_workbenches(@owner, ctx.id)

      {:messages, messages} = Process.info(self(), :messages)
      refute Enum.any?(messages, &match?({ref, _} when is_reference(ref), &1))
    end

    test "concurrent calls get their own answers, whatever the order and the noise", ctx do
      provider = connect(ctx)

      ScriptedWorkbenchProvider.script(provider, "agent/attach", fn %{"lastReceived" => n} ->
        {:hold, "attach#{n}"}
      end)

      tasks =
        for n <- 1..3,
            do: Task.async(fn -> WorkbenchProviders.attach_agent(@owner, ctx.id, "wb_1", n) end)

      for _ <- 1..3, do: assert_receive({:from_matara, "agent/attach", _})

      ScriptedWorkbenchProvider.reply_to(provider, 999_999, {:ok, %{"lastReceived" => 0}})

      for n <- [3, 2, 1] do
        ScriptedWorkbenchProvider.reply(
          provider,
          "attach#{n}",
          {:ok, %{"lastReceived" => n * 10}}
        )
      end

      ScriptedWorkbenchProvider.reply(provider, "attach1", {:ok, %{"lastReceived" => 77}})

      assert Enum.map(tasks, &Task.await/1) == [{:ok, 10}, {:ok, 20}, {:ok, 30}]
      assert WorkbenchProviders.get_workbench_provider!(@owner, ctx.id).connected
    end

    test "an answer that does not fit the method is an invalid response", ctx do
      provider = connect(ctx)
      ScriptedWorkbenchProvider.script(provider, "agent/attach", {:ok, %{}})

      ScriptedWorkbenchProvider.script(
        provider,
        "workbench/list",
        {:ok, %{"workbenches" => [%{}]}}
      )

      assert {:error, :invalid_response} =
               WorkbenchProviders.attach_agent(@owner, ctx.id, "wb_1", 0)

      assert {:error, :invalid_response} = WorkbenchProviders.list_workbenches(@owner, ctx.id)
    end

    test "a provider that is not connected cannot be called", ctx do
      assert {:error, :not_connected} =
               WorkbenchProviders.create_workbench(@owner, ctx.id, "wb_1", "a")

      assert {:error, :not_connected} =
               WorkbenchProviders.send_agent_message(@owner, ctx.id, "wb_1", 1, "{}")
    end

    test "a call in flight fails when the provider goes away", ctx do
      provider = connect(ctx)
      ScriptedWorkbenchProvider.script(provider, "workbench/destroy", :no_answer)

      task = Task.async(fn -> WorkbenchProviders.destroy_workbench(@owner, ctx.id, "wb_1") end)
      assert_receive {:from_matara, "workbench/destroy", _}
      GenServer.stop(provider)

      assert {:error, :not_connected} = Task.await(task)
    end
  end

  describe "agent/message" do
    test "reaches the provider as a notification", ctx do
      connect(ctx)

      assert :ok =
               WorkbenchProviders.send_agent_message(
                 @owner,
                 ctx.id,
                 "wb_1",
                 7,
                 ~s({"jsonrpc":"2.0"})
               )

      assert_receive {:from_matara, "agent/message",
                      %{"workbenchId" => "wb_1", "seq" => 7, "message" => ~s({"jsonrpc":"2.0"})}}
    end
  end

  describe "events" do
    test "what a provider says is published", ctx do
      provider = connect(ctx)
      id = ctx.id
      WorkbenchProviders.subscribe_to_agent(id, "wb_1")
      WorkbenchProviders.subscribe_to_agent(id, "wb_2")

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

    test "a non-integer exit code is absent", ctx do
      provider = connect(ctx)
      id = ctx.id
      WorkbenchProviders.subscribe_to_agent(id, "wb_1")

      ScriptedWorkbenchProvider.notify(provider, "agent/exited", %{
        "workbenchId" => "wb_1",
        "exitCode" => "x"
      })

      assert_receive {:workbench_provider, ^id, {:agent_exited, "wb_1", nil}}
    end

    test "client messages and exits go only to the topic of their Workbench", ctx do
      provider = connect(ctx)
      id = ctx.id
      WorkbenchProviders.subscribe_to_workbench_providers()
      WorkbenchProviders.subscribe_to_agent(id, "wb_1")

      for wb <- ["wb_1", "wb_2"] do
        ScriptedWorkbenchProvider.notify(provider, "client/message", %{
          "workbenchId" => wb,
          "seq" => 1,
          "message" => "{}"
        })

        ScriptedWorkbenchProvider.notify(provider, "agent/exited", %{"workbenchId" => wb})
      end

      ScriptedWorkbenchProvider.notify(provider, "workbench/changed", %{
        "workbench" => workbench("wb_3", "a")
      })

      assert_receive {:workbench_provider, ^id, {:workbench_changed, _}}

      assert_receive {:workbench_provider, ^id, {:client_message, "wb_1", 1, "{}"}}
      assert_receive {:workbench_provider, ^id, {:agent_exited, "wb_1", nil}}
      refute_received {:workbench_provider, _, {:client_message, _, _, _}}
      refute_received {:workbench_provider, _, {:agent_exited, _, _}}
    end

    test "malformed notifications are dropped and logged", ctx do
      provider = connect(ctx)
      WorkbenchProviders.subscribe_to_agent(ctx.id, "ok")

      log =
        ExUnit.CaptureLog.capture_log(fn ->
          for {method, params} <- [
                {"workbench/changed", %{"workbench" => %{"state" => "ready"}}},
                {"client/message", %{"workbenchId" => "wb_1", "seq" => 0, "message" => "{}"}},
                {"agent/exited", %{"seq" => 1}},
                {"unknown", %{}},
                {"client/message", %{"workbenchId" => "ok", "seq" => 1, "message" => "m"}}
              ] do
            ScriptedWorkbenchProvider.notify(provider, method, params)
          end

          assert_receive {:workbench_provider, _, {:client_message, "ok", 1, "m"}}
        end)

      assert log =~ "malformed workbench/changed notification"
      assert log =~ "malformed client/message notification"
      assert log =~ "malformed agent/exited notification"
      refute log =~ "unknown"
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

    test "a socket that dies without terminate still publishes the disconnect", ctx do
      connect(ctx, offers: [offer("a")])
      assert_receive {:workbench_provider, _, {:offers, _}}
      socket = :global.whereis_name({Matara.WorkbenchProviders.Connections, ctx.id})

      Process.exit(socket, :kill)

      id = ctx.id
      assert_receive {:workbench_provider, ^id, :disconnected}
      assert {:error, :not_connected} = WorkbenchProviders.list_offers(@owner, id)
      refute WorkbenchProviders.get_workbench_provider!(@owner, id).connected
    end

    test "only the connection that holds the registration publishes", ctx do
      connect(ctx)
      assert_receive {:workbench_provider, _, {:offers, []}}

      other =
        Task.async(fn ->
          WorkbenchProviders.publish_workbench_provider_event(ctx.id, {:offers, [:stale]})
        end)

      Task.await(other)

      assert :not_connected = WorkbenchProviders.store_offers(ctx.id, [:stale])
      refute_receive {:workbench_provider, _, {:offers, [:stale]}}, 100
      assert {:ok, []} = WorkbenchProviders.list_offers(@owner, ctx.id)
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
