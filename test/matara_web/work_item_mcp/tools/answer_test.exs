defmodule MataraWeb.WorkItemMcp.Tools.AnswerTest do
  use MataraWeb.WorkItemMcpCase, async: true

  alias MataraWeb.WorkItemMcp.Tools.Answer

  setup do
    supplier_fixture()
  end

  test "answers an Ask addressed to the Work Item", ctx do
    child_id = child_fixture(ctx)
    {:ok, ask} = post_ask(worker_scope(child_id), child_id, %{"text" => "Which branch?"})
    ask_id = to_string(ask.id)

    assert {:ok, %{"id" => ^ask_id, "state" => "answered", "answer" => "Main"}} =
             call_tool(Answer, ctx.supplier, %{"ask_id" => ask_id, "answer" => "Main"})
  end

  test "its schema requires an Ask id and an answer" do
    assert {:error, [_ | _]} = Answer.mcp_schema(%{"answer" => "Main"})
    assert {:error, [_ | _]} = Answer.mcp_schema(%{"ask_id" => "bad", "answer" => "Main"})
  end
end
