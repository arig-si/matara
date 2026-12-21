defmodule MataraWeb.WorkItemMcp.Tools.AcceptTest do
  use MataraWeb.WorkItemMcpCase, async: true

  alias MataraWeb.WorkItemMcp.Tools.Accept

  setup do
    supplier_fixture()
  end

  test "accepts a returned Work Item", ctx do
    child_id = returned_child_fixture(ctx)

    assert {:ok, %{"id" => ^child_id, "state" => "accepted"}} =
             call_tool(Accept, ctx.supplier, %{"work_item_id" => child_id})
  end

  test "its schema requires a Work Item id" do
    assert {:error, [_ | _]} = Accept.mcp_schema(%{"work_item_id" => "bad"})
  end
end
