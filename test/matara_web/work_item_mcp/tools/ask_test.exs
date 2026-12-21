defmodule MataraWeb.WorkItemMcp.Tools.AskTest do
  use MataraWeb.WorkItemMcpCase, async: true

  alias MataraWeb.WorkItemMcp.Tools.Ask

  setup do
    supplier_fixture()
  end

  test "asks the customer a question", ctx do
    assert {:ok,
            %{"id" => "ask_" <> _, "state" => "open", "text" => "Which release?", "wait" => false}} =
             call_tool(Ask, ctx.supplier, %{"text" => "Which release?"})
  end

  test "asks the supplier of a Work Item the supplier created", ctx do
    child_id = child_fixture(ctx)

    assert {:ok, %{"work_item_id" => ^child_id, "asked_to" => %{"kind" => "station"}}} =
             call_tool(Ask, ctx.supplier, %{"text" => "Ready?", "work_item_id" => child_id})
  end

  test "its schema refuses a missing text and malformed ids" do
    assert {:error, [_ | _]} = Ask.mcp_schema(%{})
    assert {:error, [_ | _]} = Ask.mcp_schema(%{"text" => "T", "work_item_id" => "bad"})
    assert {:error, [_ | _]} = Ask.mcp_schema(%{"text" => "T", "regarding" => "bad"})
  end
end
