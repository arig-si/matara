defmodule Matara.Execution.ToolHandlerTest do
  use Matara.DataCase, async: false

  import Matara.ExecutionFixtures, only: [work_item: 4]

  alias Matara.Execution.ToolHandler
  alias Matara.Execution.WorkerScope
  alias Matara.WorkSubscribers
  alias MataraWeb.WorkItemMcp.Tools

  setup do
    id = work_item(nil, %{}, %{}, [])
    :ok = WorkerScope.assign(id)
    WorkSubscribers.run(WorkSubscribers.all())
    %{id: id, handler: ToolHandler.handler(id, Tools)}
  end

  defp call(handler, name, arguments) do
    handler.("mcp/message", %{
      "serverId" => "matara",
      "method" => "tools/call",
      "params" => %{"name" => name, "arguments" => arguments}
    })
  end

  test "a tool error is the same sentence over mcp/message and from the tool", ctx do
    assert {:mcp, %{isError: true, content: [%{text: text}]}} =
             call(ctx.handler, "commit_work_item", %{})

    assert text == "understanding is required."

    assert {:error, ^text} = Tools.call("commit_work_item", WorkerScope.scope(ctx.id), %{})
  end

  test "an error that is not a sentence is turned into one by the tool", ctx do
    assert {:mcp, %{isError: true, content: [%{text: text}]}} =
             call(ctx.handler, "accept", %{"item_id" => ctx.id})

    refute text =~ "Changeset"
    refute text =~ "%{"
    assert String.ends_with?(text, ".")

    assert {:error, ^text} =
             Tools.call("accept", WorkerScope.scope(ctx.id), %{"item_id" => ctx.id})
  end

  test "arguments that are not an object are refused", ctx do
    for bad <- [[], "text", 3] do
      assert {:error, -32_602, _} = call(ctx.handler, "work_item", bad)
    end

    assert {:mcp, %{content: [_]}} = call(ctx.handler, "work_item", nil)
  end
end
