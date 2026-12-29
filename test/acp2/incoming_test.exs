defmodule ACP2.IncomingTest do
  use ExUnit.Case, async: true

  alias ACP2.Background
  alias ACP2.BackgroundWork
  alias ACP2.Capabilities
  alias ACP2.Client
  alias ACP2.ConfigOption
  alias ACP2.Cost
  alias ACP2.Incoming
  alias ACP2.McpRequest
  alias ACP2.PendingRequest
  alias ACP2.PermissionRequest
  alias ACP2.StateUpdate
  alias JSONRPC.Error
  alias JSONRPC.Notification
  alias JSONRPC.Request
  alias JSONRPC.Result

  @session "sess_abc123def456"
  @open %Client{phase: :session_open, session_id: @session, mcp_server_ids: ["tools"]}

  @brave_mode %{
    "config_id" => "brave_mode",
    "name" => "Brave Mode",
    "type" => "boolean",
    "current_value" => true
  }

  defp waiting(client, method, config_id \\ nil),
    do: %{
      client
      | pending_requests: [%PendingRequest{id: 1, method: method, config_id: config_id}]
    }

  defp update(client, update, session_id \\ @session) do
    params = %{"session_id" => session_id, "update" => update}
    Incoming.handle(client, %Notification{method: "session/update", params: params})
  end

  defp state_update(client, state),
    do: update(client, %{"session_update" => "state_update", "state" => state})

  describe "a response to initialize" do
    setup do
      %{client: waiting(%Client{}, :initialize)}
    end

    test "gives the agent's capabilities", %{client: client} do
      result = %{
        "protocol_version" => 2,
        "info" => %{"name" => "my-agent", "version" => "1.0.0"}
      }

      assert {%Client{phase: :initialized, capabilities: capabilities, pending_requests: []}, [],
              [{:initialized, capabilities}]} =
               Incoming.handle(client, %Result{id: 1, result: result})

      assert %Capabilities{} = capabilities
    end

    test "with another version is a failure", %{client: client} do
      result = %{"protocol_version" => 1, "agent_capabilities" => %{}}

      assert {%Client{phase: :initializing}, [],
              [{:request_failed, :initialize, {:unsupported_version, 1}}]} =
               Incoming.handle(client, %Result{id: 1, result: result})
    end

    test "that is an error or unreadable is a failure", %{client: client} do
      error = %Error{id: 1, code: -32_022, message: "Unsupported protocol version"}

      assert {_client, [], [{:request_failed, :initialize, ^error}]} =
               Incoming.handle(client, error)

      for result <- [nil, "ok", %{}] do
        assert {_client, [], [{:request_failed, :initialize, :invalid_response}]} =
                 Incoming.handle(client, %Result{id: 1, result: result})
      end
    end
  end

  describe "a response to session setup" do
    test "opens the session with its config options" do
      client = waiting(%Client{phase: :opening_session}, :new_session)
      result = %{"session_id" => @session, "config_options" => [@brave_mode]}

      assert {%Client{phase: :session_open, session_id: @session, config_options: options}, [],
              [{:session_ready, @session, options}]} =
               Incoming.handle(client, %Result{id: 1, result: result})

      assert [%ConfigOption{config_id: "brave_mode"}] = options
    end

    test "keeps the state a resumed session already reported" do
      client = %Client{phase: :opening_session, session_id: @session, state: :running}

      assert {%Client{phase: :session_open, state: :running}, [],
              [{:session_ready, @session, []}]} =
               client
               |> waiting(:resume_session)
               |> Incoming.handle(%Result{id: 1, result: %{}})
    end

    test "that is an error lets the caller try again" do
      client = %Client{
        phase: :opening_session,
        session_id: @session,
        state: :running,
        background: %Background{work: []}
      }

      error = %Error{id: 1, code: -32_603, message: "Internal error"}

      assert {%Client{phase: :initialized, session_id: nil, state: :idle, background: nil}, [],
              [{:request_failed, :resume_session, ^error}]} =
               client |> waiting(:resume_session) |> Incoming.handle(error)
    end
  end

  describe "a response to session/set_config_option" do
    setup do
      %{client: waiting(@open, :set_config_option, "brave_mode")}
    end

    test "replaces the list", %{client: client} do
      assert {%Client{config_options: options}, [], [{:config_option_set, "brave_mode", options}]} =
               Incoming.handle(client, %Result{
                 id: 1,
                 result: %{"config_options" => [@brave_mode]}
               })

      assert [%ConfigOption{current_value: true}] = options
    end

    test "without the list is a failure", %{client: client} do
      assert {_client, [], [{:request_failed, :set_config_option, :invalid_response}]} =
               Incoming.handle(client, %Result{id: 1, result: %{}})
    end
  end

  describe "a response to session/prompt" do
    setup do
      %{client: waiting(@open, :prompt)}
    end

    test "says the prompt was inserted", %{client: client} do
      assert {_client, [], [{:prompt_inserted, 1, "msg_user_8f7a1"}]} =
               Incoming.handle(client, %Result{
                 id: 1,
                 result: %{"message_id" => "msg_user_8f7a1"}
               })
    end

    test "is a rejection only when it is an error", %{client: client} do
      error = %Error{id: 1, code: -32_602, message: "Invalid params"}

      assert {_client, [], [{:prompt_rejected, 1, ^error}]} = Incoming.handle(client, error)

      assert {_client, [], [{:request_failed, :prompt, :invalid_response}]} =
               Incoming.handle(client, %Result{id: 1, result: %{}})
    end
  end

  test "ignores a response to a request it did not send" do
    assert {@open, [], []} = Incoming.handle(@open, %Result{id: 99, result: %{}})
    assert {@open, [], []} = Incoming.handle(@open, %Error{id: 99, code: 1, message: "?"})
  end

  describe "an mcp/message request" do
    @tools_list %{"server_id" => "tools", "request_id" => "a11f", "method" => "tools/list"}

    test "is kept until it is answered" do
      assert {%Client{mcp_requests: [request]}, [], [{:mcp_requested, 20, request}]} =
               Incoming.handle(@open, %Request{
                 id: 20,
                 method: "mcp/message",
                 params: @tools_list
               })

      assert %McpRequest{id: 20, server_id: "tools", method: "tools/list"} = request
    end

    test "can arrive before the session is ready" do
      client = %Client{phase: :opening_session, mcp_server_ids: ["tools"]}

      assert {_client, [], [{:mcp_requested, 20, _request}]} =
               Incoming.handle(client, %Request{
                 id: 20,
                 method: "mcp/message",
                 params: @tools_list
               })
    end

    test "is refused for another server, a repeated request ID and unreadable params" do
      client = %{@open | mcp_requests: [%McpRequest{id: 20, server_id: "tools", request_id: "1"}]}

      for {params, code} <- [
            {%{@tools_list | "server_id" => "other"}, -32_002},
            {%{@tools_list | "request_id" => "1"}, -32_602},
            {%{}, -32_602},
            {[], -32_602}
          ] do
        assert {^client, [%Error{id: 21, code: ^code}], []} =
                 Incoming.handle(client, %Request{id: 21, method: "mcp/message", params: params})
      end
    end
  end

  describe "a session/request_permission request" do
    test "is kept until it is answered" do
      params = %{
        "session_id" => @session,
        "title" => "Approve file edit?",
        "options" => [
          %{"option_id" => "allow-once", "name" => "Allow once", "kind" => "allow_once"}
        ]
      }

      assert {%Client{permission_requests: [request]}, [], [{:permission_requested, 5, request}]} =
               Incoming.handle(@open, %Request{
                 id: 5,
                 method: "session/request_permission",
                 params: params
               })

      assert %PermissionRequest{id: 5, title: "Approve file edit?"} = request
    end

    test "is refused when unreadable" do
      assert {@open, [%Error{id: 5, code: -32_602}], []} =
               Incoming.handle(@open, %Request{
                 id: 5,
                 method: "session/request_permission",
                 params: %{}
               })
    end
  end

  test "refuses a request it doesn't know and ignores such a notification" do
    assert {@open, [%Error{id: 9, code: -32_601}], []} =
             Incoming.handle(@open, %Request{id: 9, method: "fs/read_text_file", params: %{}})

    assert {@open, [], []} =
             Incoming.handle(@open, %Notification{method: "_vendor/notice", params: %{}})
  end

  describe "a session/update notification" do
    test "reports a change of state once" do
      assert {client, [], [{:state_changed, %StateUpdate{state: :running}}]} =
               state_update(@open, "running")

      assert {^client, [], []} = state_update(client, "running")
    end

    test "keeps the latest background work, also when the state stays" do
      idle = %{"session_update" => "state_update", "state" => "idle"}
      terminal = %{"type" => "terminal", "terminal_id" => "3"}

      assert {%Client{background: %Background{work: [%BackgroundWork{terminal_id: "3"}]}} = client,
              [], []} = update(@open, Map.put(idle, "background", [terminal]))

      assert {%Client{background: %Background{work: []}} = client, [], []} =
               update(client, Map.put(idle, "background", []))

      assert {%Client{background: nil}, [], []} = update(client, idle)
    end

    test "keeps the background work that comes with a change of state" do
      running = %{"session_update" => "state_update", "state" => "running", "background" => []}

      assert {%Client{state: :running, background: background}, [],
              [{:state_changed, %StateUpdate{background: background}}]} = update(@open, running)

      assert %Background{work: []} = background
    end

    test "reports the cost when there is one" do
      update = %{
        "session_update" => "usage_update",
        "cost" => %{"amount" => 0.045, "currency" => "USD"}
      }

      assert {@open, [], [{:cost_reported, %Cost{amount: 0.045, currency: "USD"}}]} =
               update(@open, update)

      assert {@open, [], []} = update(@open, Map.delete(update, "cost"))
    end

    test "replaces the config options without an event" do
      update = %{"session_update" => "config_option_update", "config_options" => [@brave_mode]}

      assert {%Client{config_options: [%ConfigOption{config_id: "brave_mode"}]}, [], []} =
               update(@open, update)
    end

    test "is ignored for another session, an unused kind and unreadable params" do
      running = %{"session_update" => "state_update", "state" => "running"}

      assert {@open, [], []} = update(@open, running, "sess_child_1")
      assert {@open, [], []} = update(@open, %{"session_update" => "agent_message_chunk"})
      assert {@open, [], []} = update(@open, %{"session_update" => "state_update"})

      assert {@open, [], []} =
               Incoming.handle(@open, %Notification{method: "session/update", params: []})
    end
  end
end
