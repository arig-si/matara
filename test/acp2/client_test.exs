defmodule ACP2.ClientTest do
  use ExUnit.Case, async: true

  alias ACP2.Background
  alias ACP2.BackgroundWork
  alias ACP2.Capabilities
  alias ACP2.Client
  alias ACP2.ConfigOption
  alias ACP2.McpCapabilities
  alias ACP2.McpRequest
  alias ACP2.PendingRequest
  alias ACP2.PermissionOption
  alias ACP2.PermissionRequest
  alias ACP2.PromptRequest
  alias ACP2.SelectOption
  alias ACP2.SessionCapabilities
  alias JSONRPC.Request

  test "numbers its requests and remembers them" do
    params = %PromptRequest{session_id: "s", prompt: []}

    assert {client, %Request{id: 1, method: "session/prompt", params: %{"sessionId" => "s"}}} =
             Client.request(%Client{}, :prompt, params)

    assert {%Client{pending_requests: [%PendingRequest{id: 2}, %PendingRequest{id: 1}]},
            %Request{id: 2}} = Client.request(client, :prompt, params)
  end

  test "takes a request out by its ID, whose type matters" do
    client = %Client{mcp_requests: [%McpRequest{id: "20"}, %McpRequest{id: 5}]}

    assert {:ok, %McpRequest{id: 5}, %Client{mcp_requests: [%McpRequest{id: "20"}]}} =
             Client.take(client, :mcp_requests, 5)

    assert :error = Client.take(client, :mcp_requests, 20)
  end

  test "stays whole when stored as JSON" do
    client = %Client{
      phase: :session_open,
      session_id: "s",
      state: "_paused",
      mcp_server_ids: ["tools"],
      background: %Background{
        work: [
          %BackgroundWork{type: :terminal, terminal_id: "3"},
          %BackgroundWork{type: "_watcher"}
        ]
      },
      capabilities: %Capabilities{
        session: %SessionCapabilities{mcp: %McpCapabilities{acp: %{}}, system_prompt: %{}}
      },
      config_options: [
        %ConfigOption{
          config_id: "mode",
          type: :select,
          current_value: "ask",
          options: [%SelectOption{value: "ask"}]
        },
        %ConfigOption{config_id: "brave_mode", type: :boolean, current_value: false}
      ],
      pending_requests: [%PendingRequest{id: 1, method: :prompt}],
      mcp_requests: [%McpRequest{id: "outer", params: %{"name" => "echo"}}],
      permission_requests: [
        %PermissionRequest{
          id: 5,
          options: [%PermissionOption{option_id: "a", kind: :allow_once}]
        }
      ]
    }

    for background <- [client.background, %Background{work: []}, nil] do
      client = %{client | background: background}
      stored = client |> Ecto.embedded_dump(:json) |> JSON.encode!() |> JSON.decode!()

      assert Ecto.embedded_load(Client, stored, :json) == client
    end
  end
end
