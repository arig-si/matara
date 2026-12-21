defmodule MataraWeb.WorkItemMcp.Tools.RejectTest do
  use MataraWeb.WorkItemMcpCase, async: true

  alias MataraWeb.WorkItemMcp.Tools.Reject

  setup do
    supplier_fixture()
  end

  test "rejects a returned Work Item for another attempt", ctx do
    child_id = returned_child_fixture(ctx)

    assert {:ok, %{"id" => ^child_id, "attempt" => 2}} =
             call_tool(Reject, ctx.supplier, %{"work_item_id" => child_id, "reason" => "Broken."})
  end

  test "its schema requires a reason" do
    assert {:error, [_ | _]} =
             Reject.mcp_schema(%{"work_item_id" => "wi_01h2xcejqtf2nbrexx3vqjhp41"})
  end
end
