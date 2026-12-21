defmodule MataraWeb.WorkItemMcp.Tools.ReturnResultTest do
  use MataraWeb.WorkItemMcpCase, async: true

  alias MataraWeb.WorkItemMcp.Tools.ReturnResult

  setup do
    supplier_fixture()
  end

  test "returns the result to the customer", ctx do
    item_id = ctx.item_id

    assert {:ok, %{"id" => ^item_id, "state" => "in_review", "result" => "Ready."}} =
             call_tool(ReturnResult, ctx.supplier, %{"result" => "Ready."})
  end

  test "its schema requires the result" do
    assert {:error, [_ | _]} = ReturnResult.mcp_schema(%{})
  end
end
