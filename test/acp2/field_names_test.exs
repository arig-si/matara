defmodule ACP2.FieldNamesTest do
  use ExUnit.Case, async: true

  alias ACP2.FieldNames
  alias ACP2.McpServer
  alias ACP2.NewSessionRequest
  alias JSONRPC.Error
  alias JSONRPC.Notification
  alias JSONRPC.Request
  alias JSONRPC.Result

  test "turns ACP's names into ours at every depth and drops null" do
    sent = %{"configOptions" => [%{"configId" => "mode", "currentValue" => nil}]}
    read = %{"config_options" => [%{"config_id" => "mode"}]}

    assert %Result{result: ^read} = FieldNames.from_acp(%Result{id: 1, result: sent})

    assert %Request{params: ^read} =
             FieldNames.from_acp(%Request{id: 1, method: "m", params: sent})

    assert %Notification{params: ^read} =
             FieldNames.from_acp(%Notification{method: "m", params: sent})
  end

  test "leaves tool call arguments and error data as they are" do
    params = %{"arguments" => %{"messageText" => "hello", "to" => nil}}
    data = %{"retryAfter" => nil}

    assert %Request{params: %{"server_id" => "tools", "params" => ^params}} =
             FieldNames.from_acp(%Request{
               id: 1,
               method: "mcp/message",
               params: %{"serverId" => "tools", "params" => params}
             })

    assert %Result{result: %{"error" => %{"data" => ^data}}} =
             FieldNames.from_acp(%Result{id: 1, result: %{"error" => %{"data" => data}}})

    error = %Error{id: 1, code: 1, message: "?", data: data}
    assert FieldNames.from_acp(error) == error
  end

  test "turns structs into maps with ACP's names, without what is not set" do
    request = %NewSessionRequest{
      cwd: "/w",
      mcp_servers: [%McpServer{name: "tools", server_id: "t1"}]
    }

    assert FieldNames.to_acp(request) == %{
             "cwd" => "/w",
             "mcpServers" => [%{"type" => "acp", "name" => "tools", "serverId" => "t1"}]
           }
  end
end
