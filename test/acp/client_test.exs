defmodule ACP.ClientTest do
  use ExUnit.Case, async: true

  alias ACP.Client
  alias ACP.SessionSettings

  defp turn(lines, observer \\ nil) do
    script = """
    read -r init
    echo '{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":1}}'
    read -r session
    echo '{"jsonrpc":"2.0","id":2,"result":{"sessionId":"s"}}'
    read -r prompt
    #{lines}
    """

    Client.with_session(
      {:local, "/bin/sh", ["-c", script]},
      "/workspace",
      [],
      nil,
      fn session -> Client.prompt(session, "Test", 1, timeout: 1000, observer: observer) end,
      timeout: 1000
    )
  end

  defp chunk(text, session \\ "s", kind \\ "agent_message_chunk") do
    "echo '" <>
      JSON.encode!(%{
        jsonrpc: "2.0",
        method: "session/update",
        params: %{
          sessionId: session,
          update: %{sessionUpdate: kind, content: %{type: "text", text: text}}
        }
      }) <> "'"
  end

  test "losing a Workbench interrupts local inference even while the Harness is connected" do
    script = """
    read -r init
    echo '{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":1}}'
    read -r session
    echo '{"jsonrpc":"2.0","id":2,"result":{"sessionId":"s"}}'
    read -r prompt
    read -r next
    """

    bench = {self(), "lost"}

    result =
      Client.with_session(
        {:local, "/bin/sh", ["-c", script]},
        "/workspace",
        [],
        nil,
        fn session ->
          send(self(), {bench, {:exit_status, 1}})
          Client.prompt(session, "Test", 1, timeout: 1000)
        end,
        exit_source: bench
      )

    assert {:error, {:exit, 1}} = result
  end

  test "idle sessions distinguish timeouts, interruption and loss of their exit source" do
    source = make_ref()

    stream =
      {:stream,
       fn ->
         write = fn line ->
           %{"id" => id} = JSON.decode!(line)
           result = if id == 1, do: %{protocolVersion: 1}, else: %{sessionId: "s"}
           reply = JSON.encode!(%{jsonrpc: "2.0", id: id, result: result})
           send(self(), {source, {:data, {:eol, reply}}})
         end

         {source, write}
       end}

    exit_source = make_ref()

    Client.with_session(
      stream,
      "/workspace",
      [],
      nil,
      fn session ->
        assert :timeout = Client.await_interrupt(session, 0)
        send(self(), :interrupt_acp)
        assert :interrupted = Client.await_interrupt(session, 0)
        send(self(), {exit_source, {:exit_status, 1}})
        assert {:error, {:exit, 1}} = Client.await_interrupt(session, 0)
      end,
      exit_source: exit_source
    )
  end

  test "a session confirms the caller's title before the first prompt" do
    source = make_ref()

    write = fn line ->
      %{"method" => method, "id" => id, "params" => params} = JSON.decode!(line)

      result =
        case method do
          "initialize" ->
            %{protocolVersion: 1, agentCapabilities: %{sessionCapabilities: %{title: %{}}}}

          "session/new" ->
            %{sessionId: "s"}

          "session/set_title" ->
            assert %{"sessionId" => "s", "title" => "Audio"} = params
            %{title: "Different title"}
        end

      reply = JSON.encode!(%{jsonrpc: "2.0", id: id, result: result})
      send(self(), {source, {:data, {:eol, reply}}})
    end

    assert {:unsupported, "Harness could not confirm the session title"} =
             Client.with_session(
               {:stream, fn -> {source, write} end},
               "/workspace",
               [],
               nil,
               fn _ -> flunk("unconfirmed session") end,
               config: %SessionSettings{title: "Audio"}
             )
  end

  test "a lost stream interrupts the handshake before any prompt" do
    source = make_ref()

    stream =
      {:stream,
       fn ->
         {source,
          fn line ->
            assert %{"method" => "initialize"} = JSON.decode!(line)
            send(self(), {source, {:exit_status, 1}})
          end}
       end}

    assert {:error, {:exit, 1}} =
             Client.with_session(stream, "/workspace", [], nil, fn _ ->
               flunk("unexpected session")
             end)
  end

  test "joins the agent's text only and preserves usage" do
    assert {:ok, %{text: "audio", usage: %{"totalTokens" => 10}}} =
             turn("""
             #{chunk("au")}
             #{chunk("private", "s", "agent_thought_chunk")}
             #{chunk("dio")}
             echo '{"jsonrpc":"2.0","id":3,"result":{"stopReason":"end_turn","usage":{"totalTokens":10}}}'
             """)
  end

  test "forwards usage as it arrives even if the harness exits before answering" do
    observer =
      {0,
       fn n, event ->
         send(self(), {:update, n, event})
         n + 1
       end}

    assert {:error, {:exit, 7}} =
             turn(
               """
               echo '{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"s","update":{"sessionUpdate":"usage_update","used":120,"size":500}}}'
               echo '{"jsonrpc":"2.0","method":"_example/usage","params":{"sessionId":"s","usage":{"inputTokens":10,"outputTokens":4}}}'
               echo '{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"s","update":{"sessionUpdate":"usage_update","cost":{"amount":0.5,"currency":"USD"}}}}'
               exit 7
               """,
               observer
             )

    assert_received {:update, 0,
                     {:extension, "_example/usage",
                      %{"usage" => %{"inputTokens" => 10, "outputTokens" => 4}}}}

    assert_received {:update, 1, {:cost, %{"amount" => 0.5}, nil}}
    refute_received {:update, _, _}
  end

  test "a burst of text preserves the cost notification before the final totals" do
    observer = {[], fn events, event -> [event | events] end}

    frames = """
    i=0
    while [ "$i" -lt 128 ]; do
      #{chunk("x")}
      i=$((i + 1))
    done
    echo '{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"s","update":{"sessionUpdate":"usage_update","cost":{"amount":0.5,"currency":"USD"}}}}'
    echo '{"jsonrpc":"2.0","id":3,"result":{"stopReason":"end_turn","usage":{"totalTokens":128}}}'
    """

    assert {:ok,
            %{
              text: text,
              state: [
                {:end_turn, %{"totalTokens" => 128}},
                {:cost, %{"amount" => 0.5}, nil}
              ]
            }} = turn(frames, observer)

    assert text == String.duplicate("x", 128)
  end

  test "a frame cannot be both a callback and a successful response" do
    assert {:error, :invalid_response} =
             turn("""
             #{chunk("text")}
             echo '{"jsonrpc":"2.0","id":3,"method":"mcp/message","params":{},"result":{"stopReason":"end_turn"}}'
             """)
  end

  test "local Harnesses inherit no host home directory" do
    assert {:ok, %{text: "isolated"}} =
             turn("""
             test -z "$HOME" || exit 4
             #{chunk("isolated")}
             echo '{"jsonrpc":"2.0","id":3,"result":{"stopReason":"end_turn"}}'
             """)
  end

  test "an oversized local frame fails without returning a partial reply" do
    assert {:error, :too_large} =
             turn("""
             #{chunk("partial")}
             printf '%1048577s\\n' ' '
             """)
  end

  test "never forwards another session's counters" do
    observer = {nil, fn _, _ -> flunk("unrelated usage") end}

    assert {:error, :invalid_response} =
             turn(
               """
               echo '{"jsonrpc":"2.0","method":"_example/usage","params":{"sessionId":"other","usage":{"inputTokens":10,"outputTokens":4}}}'
               """,
               observer
             )
  end

  test "rejects unrelated or malformed replies" do
    assert {:error, :invalid_response} = turn(chunk("wrong", "different"))
    assert {:error, :invalid_response} = turn("echo bad")
    assert {:error, :invalid_response} = turn(~s(echo '{"jsonrpc":"2.0","id":4,"result":{}}'))
  end

  test "returns a protocol error without leaking the agent's diagnostic" do
    assert {:error, {:rpc, -32_603}} =
             turn(~s(echo '{"jsonrpc":"2.0","id":3,"error":{"code":-32603,"message":"private"}}'))
  end

  test "does not return partial output" do
    assert {:error, {:incomplete, "cancelled"}} =
             turn("""
             #{chunk("partial")}
             echo '{"jsonrpc":"2.0","id":3,"result":{"stopReason":"cancelled"}}'
             """)

    assert {:error, {:exit, 7}} = turn("exit 7")

    assert {:error, :timeout} =
             Client.with_session(
               {:local, "/bin/sh", ["-c", "read -r init; read -r next"]},
               "/",
               [],
               nil,
               fn _ -> flunk("unexpected session") end,
               timeout: 25
             )
  end
end
