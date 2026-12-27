defmodule ACP2Test do
  use ExUnit.Case, async: true

  alias ACP2.Capabilities
  alias ACP2.Client
  alias ACP2.ConfigOption
  alias ACP2.Implementation
  alias ACP2.McpCapabilities
  alias ACP2.McpRequest
  alias ACP2.McpServer
  alias ACP2.NewSessionRequest
  alias ACP2.PermissionRequest
  alias ACP2.ResumeSessionRequest
  alias ACP2.SelectOption
  alias ACP2.SessionCapabilities
  alias ACP2.SystemPrompt
  alias ACP2.TextContent
  alias JSONRPC.Error
  alias JSONRPC.Request
  alias JSONRPC.Result

  @session "sess_abc123def456"
  @server %McpServer{name: "project-tools", server_id: "project-tools:7a72"}
  @prompt %SystemPrompt{content: [%TextContent{text: "Be brief."}]}

  @initialized %Client{
    phase: :initialized,
    capabilities: %Capabilities{
      session: %SessionCapabilities{mcp: %McpCapabilities{acp: %{}}, system_prompt: %{}}
    }
  }

  @open %Client{
    phase: :session_open,
    session_id: @session,
    config_options: [
      %ConfigOption{
        config_id: "mode",
        type: :select,
        current_value: "ask",
        options: [%SelectOption{value: "ask"}, %SelectOption{value: "code"}]
      },
      %ConfigOption{config_id: "brave_mode", type: :boolean, current_value: false}
    ]
  }

  describe "initialize/1" do
    test "asks for version 2" do
      info = %Implementation{name: "my-client", version: "1.0.0"}

      assert {%Client{phase: :initializing}, message} = ACP2.initialize(info)

      assert message == %Request{
               id: 1,
               method: "initialize",
               params: %{
                 "protocolVersion" => 2,
                 "capabilities" => %{},
                 "info" => %{"name" => "my-client", "version" => "1.0.0"}
               }
             }
    end
  end

  describe "new_session/2" do
    test "opens a session with its MCP servers and system prompt" do
      params = %NewSessionRequest{cwd: "/w", mcp_servers: [@server], system_prompt: @prompt}

      assert {:ok, %Client{phase: :opening_session, mcp_server_ids: ["project-tools:7a72"]},
              %Request{method: "session/new", params: params}} =
               ACP2.new_session(@initialized, params)

      assert params == %{
               "cwd" => "/w",
               "mcpServers" => [
                 %{"type" => "acp", "name" => "project-tools", "serverId" => "project-tools:7a72"}
               ],
               "systemPrompt" => %{
                 "mode" => "append",
                 "content" => [%{"type" => "text", "text" => "Be brief."}]
               }
             }
    end

    test "refuses what the agent does not support" do
      params = %NewSessionRequest{cwd: "/w"}
      none = %{@initialized | capabilities: %Capabilities{}}
      session = %{@initialized | capabilities: %Capabilities{session: %SessionCapabilities{}}}

      assert {:error, {:unsupported, :session}} = ACP2.new_session(none, params)

      assert {:error, {:unsupported, :mcp_over_acp}} =
               ACP2.new_session(session, %{params | mcp_servers: [@server]})

      assert {:error, {:unsupported, :system_prompt}} =
               ACP2.new_session(session, %{params | system_prompt: @prompt})
    end

    test "comes after initialize and happens once" do
      params = %NewSessionRequest{cwd: "/w"}

      assert {:error, :not_initialized} = ACP2.new_session(%Client{}, params)
      assert {:error, :session_exists} = ACP2.new_session(@open, params)
    end
  end

  describe "resume_session/2" do
    test "names the session and takes it as its own right away" do
      params = %ResumeSessionRequest{session_id: @session, cwd: "/w"}

      assert {:ok, %Client{phase: :opening_session, session_id: @session},
              %Request{method: "session/resume", params: params}} =
               ACP2.resume_session(@initialized, params)

      assert params == %{"sessionId" => @session, "cwd" => "/w", "mcpServers" => []}
    end

    test "refuses what the agent does not support" do
      client = %{@initialized | capabilities: %Capabilities{}}
      params = %ResumeSessionRequest{session_id: @session, cwd: "/w"}

      assert {:error, {:unsupported, :session}} = ACP2.resume_session(client, params)
    end
  end

  describe "set_config_option/3" do
    test "sends a value ID or a boolean" do
      assert {:ok, _client, %Request{method: "session/set_config_option", params: params}} =
               ACP2.set_config_option(@open, "mode", "code")

      assert params == %{
               "sessionId" => @session,
               "configId" => "mode",
               "type" => "id",
               "value" => "code"
             }

      assert {:ok, _client, %Request{params: %{"type" => "boolean", "value" => true}}} =
               ACP2.set_config_option(@open, "brave_mode", true)
    end

    test "sends nothing when the value is already set" do
      assert :already_set = ACP2.set_config_option(@open, "mode", "ask")
    end

    test "refuses what the agent did not list" do
      assert {:error, {:unknown_option, ["mode", "brave_mode"]}} =
               ACP2.set_config_option(@open, "model", "model-1")

      assert {:error, {:not_offered, ["ask", "code"]}} =
               ACP2.set_config_option(@open, "mode", "architect")
    end

    test "needs a session" do
      assert {:error, :no_session} = ACP2.set_config_option(@initialized, "mode", "code")
    end
  end

  describe "prompt/2" do
    test "sends text, also while the agent works" do
      assert {:ok, _client, %Request{method: "session/prompt", params: params}} =
               ACP2.prompt(%{@open | state: :running}, "Can you analyze this code?")

      assert params == %{
               "sessionId" => @session,
               "prompt" => [%{"type" => "text", "text" => "Can you analyze this code?"}]
             }
    end

    test "needs a session" do
      assert {:error, :no_session} = ACP2.prompt(@initialized, "Hello")
    end
  end

  describe "answer_mcp/3" do
    setup do
      %{client: %{@open | mcp_requests: [%McpRequest{id: 20}]}}
    end

    test "answers once", %{client: client} do
      result = %{"content" => [%{"type" => "text", "text" => "hello"}], "isError" => false}

      assert {:ok, client, %Result{id: 20, result: %{"result" => ^result}}} =
               ACP2.answer_mcp(client, 20, {:result, result})

      assert {:error, :unknown_request} = ACP2.answer_mcp(client, 20, {:result, result})
    end

    test "carries an MCP error inside a successful answer", %{client: client} do
      assert {:ok, _client, %Result{id: 20, result: result}} =
               ACP2.answer_mcp(client, 20, {:error, -32_602, "Unknown tool"})

      assert result == %{"error" => %{"code" => -32_602, "message" => "Unknown tool"}}
    end
  end

  describe "answer_permission/3" do
    setup do
      %{client: %{@open | permission_requests: [%PermissionRequest{id: 5}]}}
    end

    test "answers once with the chosen option", %{client: client} do
      assert {:ok, client, %Result{id: 5, result: result}} =
               ACP2.answer_permission(client, 5, {:selected, "allow-once"})

      assert result == %{"outcome" => %{"outcome" => "selected", "optionId" => "allow-once"}}
      assert {:error, :unknown_request} = ACP2.answer_permission(client, 5, :cancelled)
    end

    test "can cancel", %{client: client} do
      assert {:ok, _client, %Result{result: %{"outcome" => %{"outcome" => "cancelled"}}}} =
               ACP2.answer_permission(client, 5, :cancelled)
    end
  end

  describe "receive_message/2" do
    test "reads a message in ACP's own field names" do
      {:ok, client, _message} = ACP2.new_session(@initialized, %NewSessionRequest{cwd: "/w"})
      text = ~s({"jsonrpc":"2.0","id":1,"result":{"sessionId":"sess_abc123def456"}})

      assert {%Client{phase: :session_open}, [], [{:session_ready, @session, []}]} =
               ACP2.receive_message(client, text)
    end

    test "answers what is not JSON and ignores an unreadable response" do
      assert {@open, [%Error{id: nil, code: -32_700}], []} = ACP2.receive_message(@open, "{")

      assert {@open, [], []} =
               ACP2.receive_message(@open, ~s({"jsonrpc":"2.0","id":1,"error":"?"}))
    end
  end
end
