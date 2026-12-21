defmodule MataraWeb.WorkItemMcp.Tools.CancelTest do
  use MataraWeb.WorkItemMcpCase, async: true

  alias MataraWeb.WorkItemMcp.Tools.Cancel

  setup do
    supplier_fixture()
  end

  test "cancels a Work Item the supplier created", ctx do
    child_id = child_fixture(ctx)

    assert {:ok, %{"id" => ^child_id, "state" => "cancelled"}} =
             call_tool(Cancel, ctx.supplier, %{
               "work_item_id" => child_id,
               "reason" => "Not needed."
             })
  end

  test "its schema requires a Work Item id" do
    assert {:error, [_ | _]} = Cancel.mcp_schema(%{})
  end
end
