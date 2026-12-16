defmodule ACP.ClientTest do
  use ExUnit.Case, async: true

  alias ACP.Client
  alias ACP.SessionSettings

  defp prompt_turn(lines, observer \\ nil) do
    script = """
    read -r initialize_request
    echo '{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":1}}'
    read -r new_session_request
    echo '{"jsonrpc":"2.0","id":2,"result":{"sessionId":"s"}}'
    read -r prompt_request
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

  defp agent_message_chunk(text, session_id \\ "s", session_update \\ "agent_message_chunk") do
    "echo '" <>
      JSON.encode!(%{
        jsonrpc: "2.0",
        method: "session/update",
        params: %{
          sessionId: session_id,
          update: %{sessionUpdate: session_update, content: %{type: "text", text: text}}
        }
      }) <> "'"
  end

  test "losing the exit source interrupts a prompt even while the agent is connected" do
    script = """
    read -r initialize_request
    echo '{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":1}}'
    read -r new_session_request
    echo '{"jsonrpc":"2.0","id":2,"result":{"sessionId":"s"}}'
    read -r prompt_request
    read -r next
    """

    exit_source = {self(), "lost"}

    result =
      Client.with_session(
        {:local, "/bin/sh", ["-c", script]},
        "/workspace",
        [],
        nil,
        fn session ->
          send(self(), {exit_source, {:exit_status, 1}})
          Client.prompt(session, "Test", 1, timeout: 1000)
        end,
        exit_source: exit_source
      )

    assert {:error, {:exit, 1}} = result
  end

  test "idle sessions distinguish timeouts, interruption and loss of their exit source" do
    source = make_ref()

    stream =
      {:stream,
       fn ->
         write = fn line ->
           %{"id" => request_id} = JSON.decode!(line)
           result = if request_id == 1, do: %{protocolVersion: 1}, else: %{sessionId: "s"}
           response = JSON.encode!(%{jsonrpc: "2.0", id: request_id, result: result})
           send(self(), {source, {:data, {:eol, response}}})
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
      %{"method" => method, "id" => request_id, "params" => params} = JSON.decode!(line)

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

      response = JSON.encode!(%{jsonrpc: "2.0", id: request_id, result: result})
      send(self(), {source, {:data, {:eol, response}}})
    end

    assert {:unsupported, "Agent could not confirm the session title"} =
             Client.with_session(
               {:stream, fn -> {source, write} end},
               "/workspace",
               [],
               nil,
               fn _ -> flunk("unconfirmed session") end,
               session_settings: %SessionSettings{title: "Audio"}
             )
  end

  test "a permission response uses the agent request ID and selected option ID" do
    transport_id = make_ref()

    send_message = fn message ->
      line = JSON.encode!(Map.put(message, :jsonrpc, "2.0"))
      send(self(), {transport_id, {:data, {:eol, line}}})
    end

    write = fn line ->
      case JSON.decode!(line) do
        %{"method" => "initialize", "id" => request_id} ->
          send_message.(%{id: request_id, result: %{protocolVersion: 1}})

        %{"method" => "session/new", "id" => request_id} ->
          send_message.(%{id: request_id, result: %{sessionId: "session-1"}})

        %{"method" => "session/prompt", "id" => 3} ->
          send_message.(%{
            method: "session/update",
            params: %{
              sessionId: "session-1",
              update: %{sessionUpdate: "tool_call", toolCallId: "tool-2", title: "Read file"}
            }
          })

          send_message.(%{
            method: "session/request_permission",
            id: "request-3",
            params: %{
              sessionId: "session-1",
              toolCall: %{toolCallId: "tool-2"},
              options: [%{optionId: "option-4", name: "Allow once", kind: "allow_once"}]
            }
          })

        %{"id" => "request-3", "result" => %{"outcome" => outcome}} ->
          send(self(), {:permission_outcome, outcome})
          send_message.(%{id: 3, result: %{stopReason: "end_turn"}})
      end
    end

    request_handler = fn "session/request_permission", params ->
      assert %{"toolCall" => %{"title" => "Read file"}, "options" => [%{"optionId" => option_id}]} =
               params

      {:selected, option_id}
    end

    assert {:ok, _} =
             Client.with_session(
               {:stream, fn -> {transport_id, write} end},
               "/workspace",
               [],
               request_handler,
               &Client.prompt(&1, "Read", 1, timeout: 1000)
             )

    assert_received {:permission_outcome, %{"outcome" => "selected", "optionId" => "option-4"}}
  end

  test "a lost stream interrupts initialization before any prompt" do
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
             prompt_turn("""
             #{agent_message_chunk("au")}
             #{agent_message_chunk("private", "s", "agent_thought_chunk")}
             #{agent_message_chunk("dio")}
             echo '{"jsonrpc":"2.0","id":3,"result":{"stopReason":"end_turn","usage":{"totalTokens":10}}}'
             """)
  end

  test "forwards usage as it arrives even if the agent exits before answering" do
    observer =
      {0,
       fn n, event ->
         send(self(), {:update, n, event})
         n + 1
       end}

    assert {:error, {:exit, 7}} =
             prompt_turn(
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

  test "a burst of agent message chunks preserves the usage update before the prompt response" do
    observer = {[], fn events, event -> [event | events] end}

    frames = """
    i=0
    while [ "$i" -lt 128 ]; do
      #{agent_message_chunk("x")}
      i=$((i + 1))
    done
    echo '{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"s","update":{"sessionUpdate":"usage_update","cost":{"amount":0.5,"currency":"USD"}}}}'
    echo '{"jsonrpc":"2.0","id":3,"result":{"stopReason":"end_turn","usage":{"totalTokens":128}}}'
    """

    assert {:ok,
            %{
              text: text,
              observer_state: [
                {:end_turn, %{"totalTokens" => 128}},
                {:cost, %{"amount" => 0.5}, nil}
              ]
            }} = prompt_turn(frames, observer)

    assert text == String.duplicate("x", 128)
  end

  test "a JSON-RPC message cannot be both a request and a successful response" do
    assert {:error, :invalid_response} =
             prompt_turn("""
             #{agent_message_chunk("text")}
             echo '{"jsonrpc":"2.0","id":3,"method":"mcp/message","params":{},"result":{"stopReason":"end_turn"}}'
             """)
  end

  test "local agents inherit no host home directory" do
    assert {:ok, %{text: "isolated"}} =
             prompt_turn("""
             test -z "$HOME" || exit 4
             #{agent_message_chunk("isolated")}
             echo '{"jsonrpc":"2.0","id":3,"result":{"stopReason":"end_turn"}}'
             """)
  end

  test "an oversized local frame fails without returning a partial response" do
    assert {:error, :too_large} =
             prompt_turn("""
             #{agent_message_chunk("partial")}
             printf '%1048577s\\n' ' '
             """)
  end

  test "never forwards another session's counters" do
    observer = {nil, fn _, _ -> flunk("unrelated usage") end}

    assert {:error, :invalid_response} =
             prompt_turn(
               """
               echo '{"jsonrpc":"2.0","method":"_example/usage","params":{"sessionId":"other","usage":{"inputTokens":10,"outputTokens":4}}}'
               """,
               observer
             )
  end

  test "rejects unrelated or malformed responses" do
    assert {:error, :invalid_response} = prompt_turn(agent_message_chunk("wrong", "different"))
    assert {:error, :invalid_response} = prompt_turn("echo bad")

    assert {:error, :invalid_response} =
             prompt_turn(~s(echo '{"jsonrpc":"2.0","id":4,"result":{}}'))
  end

  test "returns a protocol error without leaking the agent's diagnostic" do
    assert {:error, {:rpc, -32_603}} =
             prompt_turn(
               ~s(echo '{"jsonrpc":"2.0","id":3,"error":{"code":-32603,"message":"private"}}')
             )
  end

  test "does not return partial output" do
    assert {:error, {:incomplete, "cancelled"}} =
             prompt_turn("""
             #{agent_message_chunk("partial")}
             echo '{"jsonrpc":"2.0","id":3,"result":{"stopReason":"cancelled"}}'
             """)

    assert {:error, {:exit, 7}} = prompt_turn("exit 7")

    assert {:error, :timeout} =
             Client.with_session(
               {:local, "/bin/sh", ["-c", "read -r initialize_request; read -r next"]},
               "/",
               [],
               nil,
               fn _ -> flunk("unexpected session") end,
               timeout: 25
             )
  end
end
