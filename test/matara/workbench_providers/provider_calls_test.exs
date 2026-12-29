defmodule Matara.WorkbenchProviders.ProviderCallsTest do
  use Matara.DataCase, async: false

  import Matara.WorkbenchProvidersFixtures

  import MataraWeb.ScriptedWorkbenchProvider,
    only: [offer: 1, offer: 3, workbench: 2, workbench: 4]

  alias Matara.Access.AccessToken
  alias Matara.Access.Scope
  alias Matara.WorkbenchProviders
  alias Matara.WorkbenchProviders.Command
  alias Matara.WorkbenchProviders.CommandResult
  alias Matara.WorkbenchProviders.FileRead
  alias Matara.WorkbenchProviders.FileWrite
  alias Matara.WorkbenchProviders.Offer
  alias Matara.WorkbenchProviders.ProviderError
  alias Matara.WorkbenchProviders.Workbench
  alias MataraWeb.ScriptedWorkbenchProvider

  @owner %Scope{kind: :user, role: :owner}
  @access_token %AccessToken{token: "secret"}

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

  defp call(fun, scope, id), do: outcome(apply(WorkbenchProviders, fun, [scope, id]))
  defp call(fun, scope, id, a), do: outcome(apply(WorkbenchProviders, fun, [scope, id, a]))
  defp call(fun, scope, id, a, b), do: outcome(apply(WorkbenchProviders, fun, [scope, id, a, b]))

  defp call(fun, scope, id, a, b, c),
    do: outcome(apply(WorkbenchProviders, fun, [scope, id, a, b, c]))

  defp outcome({:ok, ref}) do
    receive do
      {^ref, reply} -> reply
      {:DOWN, ^ref, _, _, _} -> {:error, :not_connected}
    after
      2_000 -> :no_answer
    end
  end

  defp outcome({:error, _reason} = error), do: error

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
      log =
        ExUnit.CaptureLog.capture_log(fn ->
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
        end)

      assert log =~ "Could not read the offers of Workbench Provider #{ctx.id}: malformed answer"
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
      assert :ok = call(:destroy_workbench, @owner, ctx.id, "wb_1")
      refute_received {:from_matara, "offers/list", _}

      ScriptedWorkbenchProvider.script(provider, "offers/list", {:ok, %{"offers" => []}})
      ScriptedWorkbenchProvider.reply(provider, "first", {:ok, %{"offers" => [offer("a")]}})

      assert_receive {:from_matara, "offers/list", _}
      assert_receive {:workbench_provider, _, {:offers, []}}
      refute_receive {:from_matara, "offers/list", _}, 200
    end

    test "offers over the limits are refused", ctx do
      log =
        ExUnit.CaptureLog.capture_log(fn ->
          labels = Map.new(1..51, &{"k#{&1}", "v"})

          provider =
            connect(ctx,
              script: %{"offers/list" => {:ok, %{"offers" => [offer("a", labels, 1)]}}}
            )

          assert_receive {:from_matara, "offers/list", _}
          assert {:error, :not_known_yet} = WorkbenchProviders.list_offers(@owner, ctx.id)

          ScriptedWorkbenchProvider.script(
            provider,
            "offers/list",
            {:ok, %{"offers" => [offer("a")]}}
          )

          assert_receive {:workbench_provider, _, {:offers, [_]}}, 1_000
        end)

      assert log =~ "Could not read the offers of Workbench Provider #{ctx.id}"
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
    test "workbench/create sends the Workbench, offer and access token and returns :ok", ctx do
      provider = connect(ctx)
      ScriptedWorkbenchProvider.script(provider, "workbench/create", {:ok, %{}})

      assert :ok = call(:create_workbench, @owner, ctx.id, "wb_1", "audio", @access_token)

      assert_receive {:from_matara, "workbench/create",
                      %{"workbenchId" => "wb_1", "offer" => "audio", "accessToken" => "secret"}}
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
              ]} = call(:list_workbenches, @owner, ctx.id)
    end

    test "workbench/destroy, agent/start and agent/attach", ctx do
      provider = connect(ctx)
      ScriptedWorkbenchProvider.script(provider, "workbench/destroy", {:ok, %{}})
      ScriptedWorkbenchProvider.script(provider, "agent/start", {:ok, %{}})

      ScriptedWorkbenchProvider.script(provider, "agent/attach", fn %{"lastReceived" => n} ->
        {:ok, %{"lastReceived" => n + 2}}
      end)

      assert :ok = call(:destroy_workbench, @owner, ctx.id, "wb_1")
      assert :ok = call(:start_agent, @owner, ctx.id, "wb_1", "claude-code")
      assert {:ok, 5} = call(:attach_agent, @owner, ctx.id, "wb_1", 3)

      ScriptedWorkbenchProvider.script(provider, "agent/stop", {:ok, %{}})
      assert :ok = call(:stop_agent, @owner, ctx.id, "wb_1")
      assert_receive {:from_matara, "agent/stop", %{"workbenchId" => "wb_1"}}

      ScriptedWorkbenchProvider.script(
        provider,
        "agent/stop",
        {:error, -32_004, "Unknown Workbench"}
      )

      assert {:error, %{code: -32_004}} = call(:stop_agent, @owner, ctx.id, "wb_2")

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
               call(:create_workbench, @owner, ctx.id, "wb_1", "audio", @access_token)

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
               call(:list_workbenches, @owner, ctx.id)

      assert String.length(message) == 4_000

      ScriptedWorkbenchProvider.script(
        provider,
        "workbench/list",
        {:ok, %{"workbenches" => [huge]}}
      )

      assert {:error, :invalid_response} = call(:list_workbenches, @owner, ctx.id)
    end

    test "calls that cannot be sent do not crash the connection", ctx do
      log =
        ExUnit.CaptureLog.capture_log(fn ->
          provider = connect(ctx)
          ScriptedWorkbenchProvider.script(provider, "workbench/create", {:ok, %{}})

          assert {:error, :invalid_request} =
                   call(:create_workbench, @owner, ctx.id, <<255>>, "audio", @access_token)

          assert :ok = call(:create_workbench, @owner, ctx.id, "wb_1", "audio", @access_token)

          assert :ok = WorkbenchProviders.send_agent_message(@owner, ctx.id, "wb_1", 1, <<255>>)

          ScriptedWorkbenchProvider.script(
            provider,
            "workbench/list",
            {:ok, %{"workbenches" => []}}
          )

          assert {:ok, []} = call(:list_workbenches, @owner, ctx.id)
          refute_received {:from_matara, "agent/message", _}
        end)

      assert log =~ "Dropped an agent/message that does not fit the protocol"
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
               call(:create_workbench, @owner, ctx.id, "wb_1", "audio", @access_token)

      assert {:error, %ProviderError{code: -32_003, data: %{"harness" => "x"}}} =
               call(:start_agent, @owner, ctx.id, "wb_1", "x")
    end

    test "exec sends the command and returns what it ended with", ctx do
      provider = connect(ctx)

      ScriptedWorkbenchProvider.script(
        provider,
        "workbench/exec",
        {:ok, %{"exitCode" => 3, "stdout" => "out!", "stderr" => "err!", "truncated" => true}}
      )

      command = %Command{command: ["true"], timeout_ms: 1_000}

      assert {:ok, %CommandResult{exit_code: 3, truncated: true} = result} =
               call(:exec_workbench, @owner, ctx.id, "wb_1", command)

      assert %{stdout: "out!", stderr: "err!"} = result
      refute inspect(result) =~ "out!"
      refute inspect(result) =~ "err!"

      assert_receive {:from_matara, "workbench/exec", params}

      assert params == %{
               "workbenchId" => "wb_1",
               "command" => ["true"],
               "env" => %{},
               "timeoutMs" => 1_000
             }

      ScriptedWorkbenchProvider.script(provider, "workbench/exec", {:ok, %{}})

      assert {:error, :invalid_response} =
               call(:exec_workbench, @owner, ctx.id, "wb_1", command)
    end

    test "a file write names the address and hides it from inspection", ctx do
      provider = connect(ctx)
      ScriptedWorkbenchProvider.script(provider, "file/write", {:ok, %{}})

      file_write = %FileWrite{
        path: "images/cat.png",
        from: "https://files.example/cat.png?signature=abc",
        timeout_ms: 1_000
      }

      assert :ok = call(:write_file, @owner, ctx.id, "wb_1", file_write)
      refute inspect(file_write) =~ "signature"

      assert_receive {:from_matara, "file/write", params}

      assert params == %{
               "workbenchId" => "wb_1",
               "path" => "images/cat.png",
               "from" => "https://files.example/cat.png?signature=abc",
               "timeoutMs" => 1_000
             }
    end

    test "a file read names the address, hides it from inspection and answers the bytes", ctx do
      provider = connect(ctx)
      ScriptedWorkbenchProvider.script(provider, "file/read", {:ok, %{"bytes" => 48_213}})

      file_read = %FileRead{
        path: "candidates/a.jpg",
        to: "https://storage.example/a?signature=abc",
        timeout_ms: 1_000
      }

      assert {:ok, 48_213} = call(:read_file, @owner, ctx.id, "wb_1", file_read)
      refute inspect(file_read) =~ "signature"

      assert_receive {:from_matara, "file/read", params}

      assert params == %{
               "workbenchId" => "wb_1",
               "path" => "candidates/a.jpg",
               "to" => "https://storage.example/a?signature=abc",
               "timeoutMs" => 1_000
             }
    end

    test "a call is accepted at once and answered by a message whenever the provider answers",
         ctx do
      provider = connect(ctx)
      ScriptedWorkbenchProvider.script(provider, "workbench/destroy", {:hold, "slow"})

      assert {:ok, ref} = WorkbenchProviders.destroy_workbench(@owner, ctx.id, "wb_1")
      assert_receive {:from_matara, "workbench/destroy", _}
      refute_receive {^ref, _}, 150

      ScriptedWorkbenchProvider.reply(provider, "slow", {:ok, %{}})
      assert_receive {^ref, :ok}
    end

    test "a call whose connection goes away is answered as down", ctx do
      provider = connect(ctx)
      ScriptedWorkbenchProvider.script(provider, "workbench/destroy", :no_answer)

      assert {:ok, ref} = WorkbenchProviders.destroy_workbench(@owner, ctx.id, "wb_1")
      assert_receive {:from_matara, "workbench/destroy", _}
      GenServer.stop(provider)

      assert_receive {:DOWN, ^ref, :process, _, _}, 2_000
    end

    test "concurrent calls get their own answers, whatever the order and the noise", ctx do
      provider = connect(ctx)

      ScriptedWorkbenchProvider.script(provider, "agent/attach", fn %{"lastReceived" => n} ->
        {:hold, "attach#{n}"}
      end)

      tasks =
        for n <- 1..3,
            do: Task.async(fn -> call(:attach_agent, @owner, ctx.id, "wb_1", n) end)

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
               call(:attach_agent, @owner, ctx.id, "wb_1", 0)

      assert {:error, :invalid_response} = call(:list_workbenches, @owner, ctx.id)
    end

    test "a provider that is not connected cannot be called", ctx do
      assert {:error, :not_connected} =
               call(:create_workbench, @owner, ctx.id, "wb_1", "a", @access_token)

      assert {:error, :not_connected} =
               WorkbenchProviders.send_agent_message(@owner, ctx.id, "wb_1", 1, "{}")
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

  describe "messages/ack" do
    test "reaches the provider as a notification", ctx do
      connect(ctx)

      assert :ok = WorkbenchProviders.send_messages_ack(@owner, ctx.id, "wb_1", 7)

      assert_receive {:from_matara, "messages/ack",
                      %{"workbenchId" => "wb_1", "lastReceived" => 7}}
    end

    test "an acknowledgement from a provider is published", ctx do
      provider = connect(ctx)
      id = ctx.id
      WorkbenchProviders.subscribe_to_agent(id, "wb_1")

      ScriptedWorkbenchProvider.notify(provider, "messages/ack", %{
        "workbenchId" => "wb_1",
        "lastReceived" => 4
      })

      assert_receive {:workbench_provider, ^id, {:messages_ack, "wb_1", 4}}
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

    test "changes, client messages and exits go only to the topic of their Workbench", ctx do
      provider = connect(ctx)
      id = ctx.id
      WorkbenchProviders.subscribe_to_workbench_providers()
      WorkbenchProviders.subscribe_to_agent(id, "wb_1")
      WorkbenchProviders.subscribe_to_agent(id, "wb_3")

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

      assert_receive {:workbench_provider, ^id, {:workbench_changed, %Workbench{id: "wb_3"}}}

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
