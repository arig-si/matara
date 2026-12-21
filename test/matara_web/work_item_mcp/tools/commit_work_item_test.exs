defmodule MataraWeb.WorkItemMcp.Tools.CommitWorkItemTest do
  use MataraWeb.WorkItemMcpCase, async: true

  alias MataraWeb.WorkItemMcp.Tools.CommitWorkItem

  setup do
    supplier_fixture()
  end

  test "commits to a Work Item in handoff" do
    ctx = supplier_fixture()
    child_id = child_fixture(ctx)

    assert {:ok, %{"id" => ^child_id, "state" => "in_work", "commitment" => "Understood"}} =
             call_tool(CommitWorkItem, worker(child_id), %{"understanding" => "Understood"})
  end

  test "refuses a Work Item that is in work", ctx do
    assert {:error, %{"code" => "rule"}} =
             call_tool(CommitWorkItem, ctx.supplier, %{"understanding" => "Again"})
  end

  test "its schema requires the understanding" do
    assert {:error, [_ | _]} = CommitWorkItem.mcp_schema(%{})
  end
end
