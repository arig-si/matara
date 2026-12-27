defmodule ACP2Test do
  use ExUnit.Case, async: true

  import ACP2

  alias ACP2.Capabilities
  alias ACP2.Client
  alias ACP2.ConfigOption
  alias ACP2.Cost
  alias ACP2.Error
  alias ACP2.Implementation
  alias ACP2.McpCapabilities
  alias ACP2.McpRequest
  alias ACP2.McpServer
  alias ACP2.NewSessionRequest
  alias ACP2.PermissionOption
  alias ACP2.PermissionRequest
  alias ACP2.ResumeSessionRequest
  alias ACP2.SessionCapabilities
  alias ACP2.StateUpdate
  alias ACP2.SystemPrompt
  alias ACP2.TextContent

  @session "sess_abc123def456"
  @server "project-tools:7a72"

  @capabilities %{"session" => %{"mcp" => %{"acp" => %{}}, "systemPrompt" => %{}}}

  @mode %{
    "configId" => "mode",
    "name" => "Session Mode",
    "description" => "Controls how the agent requests permission",
    "category" => "mode",
    "type" => "select",
    "currentValue" => "ask",
    "options" => [
      %{"value" => "ask", "name" => "Ask", "description" => "Request permission first"},
      %{"value" => "code", "name" => "Code"}
    ]
  }

  @grouped_model %{
    "configId" => "model",
    "name" => "Model",
    "category" => "model",
    "type" => "select",
    "currentValue" => "model-1",
    "options" => [
      %{
        "groupId" => "recommended",
        "name" => "Recommended",
        "options" => [%{"value" => "model-1", "name" => "Model 1"}]
      },
      %{
        "groupId" => "other",
        "name" => "Other",
        "options" => [%{"value" => "model-2", "name" => "Model 2"}]
      }
    ]
  }

  @brave_mode %{
    "configId" => "brave_mode",
    "name" => "Brave Mode",
    "type" => "boolean",
    "currentValue" => false
  }

  @tool_call %{
    "serverId" => @server,
    "requestId" => "mcp-request:a11f",
    "method" => "tools/call",
    "params" => %{"name" => "echo", "arguments" => %{"messageText" => "hello", "to" => nil}}
  }

  @permission %{
    "sessionId" => @session,
    "title" => "Approve file edit?",
    "subject" => %{"type" => "tool_call", "toolCall" => %{"toolCallId" => "call_001"}},
    "options" => [
      %{"optionId" => "allow-once", "name" => "Allow once", "kind" => "allow_once"},
      %{"optionId" => "later", "name" => "Later", "kind" => "_later"}
    ]
  }

  defp wire(message), do: message |> JSONRPC.encode() |> JSON.decode!()

  defp receive_wire(client, fields),
    do: receive_message(client, JSON.encode!(Map.put(fields, "jsonrpc", "2.0")))

  defp respond(client, id, result), do: receive_wire(client, %{"id" => id, "result" => result})

  defp request(client, id, method, params),
    do: receive_wire(client, %{"id" => id, "method" => method, "params" => params})

  defp update(client, update, session_id \\ @session) do
    receive_wire(client, %{
      "method" => "session/update",
      "params" => %{"sessionId" => session_id, "update" => update}
    })
  end

  defp state_update(client, fields),
    do: update(client, Map.put(fields, "sessionUpdate", "state_update"))

  defp initializing do
    {client, message} = initialize(%Implementation{name: "my-client", version: "1.0.0"})
    {client, message}
  end

  defp initialized(capabilities \\ @capabilities) do
    {client, message} = initializing()

    {client, [], [{:initialized, _capabilities}]} =
      respond(client, message.id, %{
        "protocolVersion" => 2,
        "capabilities" => capabilities,
        "info" => %{"name" => "my-agent", "version" => "1.0.0"}
      })

    client
  end

  defp new_session_request,
    do: %NewSessionRequest{
      cwd: "/workspace/project",
      mcp_servers: [%McpServer{name: "project-tools", server_id: @server}]
    }

  defp opening do
    {:ok, client, message} = new_session(initialized(), new_session_request())
    {client, message}
  end

  defp open(config_options \\ []) do
    {client, message} = opening()

    {client, [], [{:session_ready, @session, _options}]} =
      respond(client, message.id, %{"sessionId" => @session, "configOptions" => config_options})

    client
  end

  describe "initialize" do
    test "asks for version 2" do
      {_client, message} = initializing()

      assert wire(message) == %{
               "jsonrpc" => "2.0",
               "id" => 1,
               "method" => "initialize",
               "params" => %{
                 "protocolVersion" => 2,
                 "capabilities" => %{},
                 "info" => %{"name" => "my-client", "version" => "1.0.0"}
               }
             }
    end

    test "reads support markers, where null and omitted mean unsupported" do
      assert %Capabilities{
               session: %SessionCapabilities{mcp: %McpCapabilities{acp: %{}}, system_prompt: %{}}
             } = initialized().capabilities

      for unsupported <- [%{}, %{"acp" => nil}, %{"acp" => true}] do
        assert %Capabilities{
                 session: %SessionCapabilities{
                   mcp: %McpCapabilities{acp: nil},
                   system_prompt: nil
                 }
               } = initialized(%{"session" => %{"mcp" => unsupported}}).capabilities
      end

      for unreadable <- [nil, true, %{}, %{"session" => nil}, %{"session" => true}] do
        assert %Capabilities{session: nil} = initialized(unreadable).capabilities
      end
    end

    test "reports an agent that answers with another version" do
      {client, message} = initializing()
      result = %{"protocolVersion" => 1, "agentCapabilities" => %{}}

      assert {_client, [], [{:request_failed, :initialize, {:unsupported_version, 1}}]} =
               respond(client, message.id, result)
    end

    test "reports an error and an unreadable result" do
      {client, message} = initializing()
      error = %{"code" => -32_022, "message" => "Unsupported protocol version"}

      assert {_client, [], [{:request_failed, :initialize, %JSONRPC.Error{code: -32_022}}]} =
               receive_wire(client, %{"id" => message.id, "error" => error})

      for result <- [nil, "ok", %{}, %{"protocolVersion" => 2}] do
        assert {_client, [], [{:request_failed, :initialize, :invalid_response}]} =
                 respond(client, message.id, result)
      end
    end
  end

  describe "session setup" do
    test "opens a session with its MCP servers and system prompt" do
      params = %{
        new_session_request()
        | system_prompt: %SystemPrompt{content: [%TextContent{text: "Be brief."}]}
      }

      {:ok, _client, message} = new_session(initialized(), params)

      assert %{"method" => "session/new", "params" => params} = wire(message)

      assert params == %{
               "cwd" => "/workspace/project",
               "mcpServers" => [
                 %{"type" => "acp", "name" => "project-tools", "serverId" => @server}
               ],
               "systemPrompt" => %{
                 "mode" => "append",
                 "content" => [%{"type" => "text", "text" => "Be brief."}]
               }
             }
    end

    test "resumes a session, which may still be running" do
      {:ok, client, message} =
        resume_session(initialized(), %ResumeSessionRequest{session_id: @session, cwd: "/w"})

      assert %{"method" => "session/resume", "params" => params} = wire(message)
      assert params == %{"sessionId" => @session, "cwd" => "/w", "mcpServers" => []}

      assert {client, [], [{:state_changed, %StateUpdate{state: :running}}]} =
               state_update(client, %{"state" => "running"})

      assert {%Client{state: :running}, [], [{:session_ready, @session, []}]} =
               respond(client, message.id, %{})
    end

    test "refuses what the agent does not support" do
      params = %NewSessionRequest{cwd: "/w"}
      prompt = %SystemPrompt{content: [%TextContent{text: "Be brief."}]}
      client = initialized(%{"session" => %{}})

      assert {:error, {:unsupported, :session}} = new_session(initialized(%{}), params)
      assert {:error, {:unsupported, :mcp_over_acp}} = new_session(client, new_session_request())

      assert {:error, {:unsupported, :system_prompt}} =
               new_session(client, %{params | system_prompt: prompt})
    end

    test "comes after initialize and happens once" do
      params = %NewSessionRequest{cwd: "/w"}
      {client, _message} = initializing()

      assert {:error, :not_initialized} = new_session(client, params)
      assert {:error, :session_exists} = new_session(open(), params)
      assert {:error, :no_session} = prompt(initialized(), "Hello")
      assert {:error, :no_session} = set_config_option(initialized(), "model", "model-1")
    end

    test "can be tried again after it fails" do
      {client, message} = opening()
      error = %{"code" => -32_603, "message" => "Internal error"}

      assert {client, [], [{:request_failed, :new_session, %JSONRPC.Error{code: -32_603}}]} =
               receive_wire(client, %{"id" => message.id, "error" => error})

      assert {:ok, _client, _message} = new_session(client, new_session_request())
    end
  end

  describe "config options" do
    test "are listed when the session is ready" do
      options = open([@mode, @grouped_model, @brave_mode]).config_options

      assert [
               %ConfigOption{config_id: "mode", type: :select, current_value: "ask"},
               %ConfigOption{config_id: "model", type: :select, current_value: "model-1"},
               %ConfigOption{config_id: "brave_mode", type: :boolean, current_value: false}
             ] = options

      assert Enum.map(options, &ConfigOption.values/1) ==
               [["ask", "code"], ["model-1", "model-2"], [true, false]]
    end

    test "skip unreadable items and keep types the client doesn't know" do
      number = %{"configId" => "n", "name" => "N", "type" => "_number", "currentValue" => 3}
      unreadable = [nil, %{}, %{@mode | "options" => []}, %{@brave_mode | "currentValue" => "on"}]

      assert [%ConfigOption{config_id: "n", type: "_number"} = option] =
               open([number | unreadable]).config_options

      assert ConfigOption.values(option) == []
    end

    test "are set by value ID or boolean, and the answer replaces the list" do
      client = open([@mode, @brave_mode])

      {:ok, _client, message} = set_config_option(client, "brave_mode", true)

      assert wire(message)["params"] ==
               %{
                 "sessionId" => @session,
                 "configId" => "brave_mode",
                 "type" => "boolean",
                 "value" => true
               }

      {:ok, changing, message} = set_config_option(client, "mode", "code")

      assert %{"method" => "session/set_config_option", "params" => params} = wire(message)

      assert params ==
               %{
                 "sessionId" => @session,
                 "configId" => "mode",
                 "type" => "id",
                 "value" => "code"
               }

      result = %{"configOptions" => [%{@mode | "currentValue" => "code"}]}

      assert {client, [], [{:config_option_set, "mode", [%ConfigOption{current_value: "code"}]}]} =
               respond(changing, message.id, result)

      assert {_client, [], [{:request_failed, :set_config_option, :invalid_response}]} =
               respond(changing, message.id, %{})

      assert :already_set = set_config_option(client, "mode", "code")
    end

    test "refuse what the agent did not list" do
      client = open([@mode])

      assert {:error, {:unknown_option, ["mode"]}} = set_config_option(client, "model", "model-1")

      assert {:error, {:not_offered, ["ask", "code"]}} =
               set_config_option(client, "mode", "architect")

      assert {:error, {:unknown_option, []}} = set_config_option(open(), "model", "model-1")
    end

    test "follow the agent's own changes" do
      update = %{"sessionUpdate" => "config_option_update", "configOptions" => [@brave_mode]}

      assert {%Client{config_options: [%ConfigOption{config_id: "brave_mode"}]}, [], []} =
               update(open([@mode]), update)
    end
  end

  describe "prompt" do
    test "is inserted once the agent answers, also while it works" do
      {client, [], _events} = state_update(open(), %{"state" => "running"})
      {:ok, client, message} = prompt(client, "Can you analyze this code?")

      assert %{"method" => "session/prompt", "params" => params} = wire(message)

      assert params == %{
               "sessionId" => @session,
               "prompt" => [%{"type" => "text", "text" => "Can you analyze this code?"}]
             }

      id = message.id

      assert {_client, [], [{:prompt_inserted, ^id, "msg_user_8f7a1"}]} =
               respond(client, id, %{"messageId" => "msg_user_8f7a1"})
    end

    test "is rejected only by an error" do
      {:ok, client, %{id: id}} = prompt(open(), "Hello")
      error = %{"code" => -32_602, "message" => "Invalid params"}

      assert {_client, [], [{:prompt_rejected, ^id, %JSONRPC.Error{code: -32_602}}]} =
               receive_wire(client, %{"id" => id, "error" => error})

      assert {_client, [], [{:request_failed, :prompt, :invalid_response}]} =
               respond(client, id, %{"messageId" => nil})
    end
  end

  describe "state updates" do
    test "report each change once, with why the agent stopped" do
      running = %{"state" => "running"}
      idle = %{"state" => "idle", "stopReason" => "end_turn"}

      assert {client, [], [{:state_changed, %StateUpdate{state: :running}}]} =
               state_update(open(), running)

      assert {^client, [], []} = state_update(client, running)

      assert {client, [], [{:state_changed, %StateUpdate{state: :idle, stop_reason: :end_turn}}]} =
               state_update(client, idle)

      assert {^client, [], []} = state_update(client, idle)
    end

    test "carry the error the agent stopped with" do
      {client, [], _events} = state_update(open(), %{"state" => "running"})

      update = %{
        "state" => "idle",
        "stopReason" => "error",
        "error" => %{"code" => -32_603, "message" => "Model unavailable"}
      }

      assert {_client, [], [{:state_changed, %StateUpdate{stop_reason: :error, error: error}}]} =
               state_update(client, update)

      assert %Error{code: -32_603, message: "Model unavailable"} = error
    end

    test "still say the agent stopped when its error is unreadable" do
      {client, [], _events} = state_update(open(), %{"state" => "running"})
      update = %{"state" => "idle", "stopReason" => "error", "error" => %{"code" => "?"}}

      assert {_client, [], [{:state_changed, %StateUpdate{state: :idle, error: nil}}]} =
               state_update(client, update)
    end

    test "keep a state or stop reason the client doesn't know" do
      assert {client, [], [{:state_changed, %StateUpdate{state: "_paused"}}]} =
               state_update(open(), %{"state" => "_paused"})

      assert {client, [], [{:state_changed, %StateUpdate{stop_reason: "_budget"}}]} =
               state_update(client, %{"state" => "idle", "stopReason" => "_budget"})

      assert {^client, [], []} = state_update(client, %{"state" => 1})
    end

    test "of another session are ignored" do
      client = open()
      update = %{"sessionUpdate" => "state_update", "state" => "running"}

      assert {^client, [], []} = update(client, update, "sess_child_1")
    end
  end

  test "reports the session's cost when the agent sends one" do
    client = open()
    usage = %{"sessionUpdate" => "usage_update", "used" => 53_000, "size" => 200_000}
    cost = %{"amount" => 0.045, "currency" => "USD"}

    assert {^client, [], [{:cost_reported, %Cost{amount: 0.045, currency: "USD"}}]} =
             update(client, Map.put(usage, "cost", cost))

    for update <- [usage, Map.put(usage, "cost", nil), Map.put(usage, "cost", "free")] do
      assert {^client, [], []} = update(client, update)
    end
  end

  describe "MCP requests" do
    test "can arrive before the session is ready and are answered once" do
      {client, _message} = opening()

      assert {client, [], [{:mcp_requested, 20, request}]} =
               request(client, 20, "mcp/message", @tool_call)

      assert %McpRequest{
               server_id: @server,
               request_id: "mcp-request:a11f",
               method: "tools/call",
               params: %{
                 "name" => "echo",
                 "arguments" => %{"messageText" => "hello", "to" => nil}
               }
             } = request

      result = %{"content" => [%{"type" => "text", "text" => "hello"}], "isError" => false}
      assert {:ok, client, message} = answer_mcp(client, 20, {:result, result})
      assert wire(message) == %{"jsonrpc" => "2.0", "id" => 20, "result" => %{"result" => result}}

      assert {:error, :unknown_request} = answer_mcp(client, 20, {:result, result})
    end

    test "carry an MCP error inside a successful answer" do
      {client, [], _events} = request(open(), "outer", "mcp/message", @tool_call)
      {:ok, _client, message} = answer_mcp(client, "outer", {:error, -32_602, "Unknown tool"})

      assert wire(message) == %{
               "jsonrpc" => "2.0",
               "id" => "outer",
               "result" => %{"error" => %{"code" => -32_602, "message" => "Unknown tool"}}
             }
    end

    test "are refused for another server, a repeated request ID and unreadable params" do
      {client, [], _events} = request(open(), 20, "mcp/message", @tool_call)

      for {params, code} <- [
            {%{@tool_call | "serverId" => "other"}, -32_002},
            {@tool_call, -32_602},
            {%{@tool_call | "requestId" => 1}, -32_602},
            {%{@tool_call | "params" => []}, -32_602},
            {[], -32_602}
          ] do
        assert {^client, [%JSONRPC.Error{id: 21, code: ^code}], []} =
                 request(client, 21, "mcp/message", params)
      end
    end
  end

  describe "permission requests" do
    test "are answered with the chosen option or cancelled" do
      assert {client, [], [{:permission_requested, 5, request}]} =
               request(open(), 5, "session/request_permission", @permission)

      assert %PermissionRequest{
               title: "Approve file edit?",
               options: [
                 %PermissionOption{option_id: "allow-once", kind: :allow_once},
                 %PermissionOption{option_id: "later", kind: "_later"}
               ]
             } = request

      {:ok, answered, message} = answer_permission(client, 5, {:selected, "allow-once"})

      assert wire(message)["result"] ==
               %{"outcome" => %{"outcome" => "selected", "optionId" => "allow-once"}}

      assert {:error, :unknown_request} = answer_permission(answered, 5, :cancelled)

      {:ok, _client, message} = answer_permission(client, 5, :cancelled)
      assert wire(message)["result"] == %{"outcome" => %{"outcome" => "cancelled"}}
    end

    test "need at least one option" do
      assert {_client, [%JSONRPC.Error{id: 5, code: -32_602}], []} =
               request(open(), 5, "session/request_permission", %{@permission | "options" => []})
    end
  end

  test "answers messages it can't read or doesn't know, and ignores the rest" do
    client = open()

    assert {^client, [%JSONRPC.Error{id: nil, code: -32_700}], []} = receive_message(client, "{")

    assert {^client, [%JSONRPC.Error{id: 9, code: -32_601}], []} =
             request(client, 9, "fs/read_text_file", %{})

    for message <- [
          %{"method" => "_vendor/notice"},
          %{"method" => "session/update", "params" => []},
          %{"id" => 99, "result" => %{}},
          %{"id" => 99, "error" => %{"code" => 1, "message" => "?"}},
          %{"id" => 99, "error" => "?"}
        ] do
      assert {^client, [], []} = receive_wire(client, message)
    end

    chunk = %{"sessionUpdate" => "agent_message_chunk", "messageId" => "m", "content" => %{}}
    assert {^client, [], []} = update(client, chunk)
  end

  test "keeps a client whole through JSON" do
    client = open([@mode, @brave_mode])
    {client, [], _events} = state_update(client, %{"state" => "_paused"})
    {client, [], _events} = request(client, "outer", "mcp/message", @tool_call)
    {client, [], _events} = request(client, 5, "session/request_permission", @permission)
    {:ok, client, _message} = prompt(client, "Hello")

    stored = client |> Ecto.embedded_dump(:json) |> JSON.encode!() |> JSON.decode!()

    assert Ecto.embedded_load(Client, stored, :json) == client
  end
end
