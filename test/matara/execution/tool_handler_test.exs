defmodule Matara.Execution.ToolHandlerTest do
  use Matara.DataCase, async: true

  import Matara.ExecutionFixtures, only: [work_item: 4]

  alias Matara.Execution.ToolHandler
  alias Matara.Execution.WorkerScope
  alias Matara.WorkSubscribers
  alias MataraWeb.WorkItemMcp.InProcess

  setup do
    id = work_item(nil, %{}, %{}, [])
    :ok = WorkerScope.assign(id)
    WorkSubscribers.run(WorkSubscribers.all())
    %{id: id, handler: ToolHandler.handler(id, InProcess)}
  end

  defp call(handler, name, arguments) do
    handler.("mcp/message", %{
      "serverId" => "matara",
      "method" => "tools/call",
      "params" => %{"name" => name, "arguments" => arguments}
    })
  end

  test "lists the tools the HTTP Work Item MCP lists", ctx do
    assert {:mcp, %{"tools" => tools, ttlMs: 0}} =
             ctx.handler.("mcp/message", %{
               "serverId" => "matara",
               "method" => "tools/list"
             })

    expected =
      Enum.map(MataraWeb.WorkItemMcp.Server.__components__(:tool), & &1.name) --
        ~w(list_media_models get_media_model generate_media)

    assert Enum.sort(Enum.map(tools, & &1["name"])) == Enum.sort(expected)
    assert length(tools) == 21
    assert Enum.all?(tools, &(is_map(&1["inputSchema"]) and is_binary(&1["description"])))
  end

  test "a call is answered as the HTTP Work Item MCP answers it", ctx do
    assert {:mcp, %{"content" => [%{"text" => text}], resultType: "complete"} = result} =
             call(ctx.handler, "work_item", %{})

    assert %{"id" => id} = JSON.decode!(text)
    assert id == ctx.id
    assert result["structuredContent"]["id"] == ctx.id
    refute result["isError"]
  end

  test "a tool that refuses is an error result with the tool's own payload", ctx do
    assert {:mcp, %{"isError" => true, "structuredContent" => %{"code" => "forbidden"}}} =
             call(ctx.handler, "accept", %{"work_item_id" => ctx.id})
  end

  test "input that does not fit the schema is refused as Anubis refuses it", ctx do
    assert {:error, -32_602, message} = call(ctx.handler, "commit_work_item", %{})
    assert message =~ "understanding"
  end

  test "arguments that are not an object are refused", ctx do
    for bad <- [[], "text", 3] do
      assert {:error, -32_602, _} = call(ctx.handler, "work_item", bad)
    end

    assert {:mcp, %{"content" => [_]}} = call(ctx.handler, "work_item", nil)
  end

  test "a tool that does not exist is refused", ctx do
    assert {:error, -32_602, message} = call(ctx.handler, "nope", %{})
    assert message =~ "Tool not found"
  end
end
