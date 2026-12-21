defmodule MataraWeb.WorkItemMcp.Tools.WorkOrderTest do
  use MataraWeb.WorkItemMcpCase, async: true

  alias MataraWeb.WorkItemMcp.Tools.WorkOrder

  setup do
    supplier_fixture()
  end

  test "answers the Work Order with its root Work Item", ctx do
    order_id = ctx.order_id
    item_id = ctx.item_id

    assert {:ok,
            %{"id" => ^order_id, "root_work_item" => %{"id" => ^item_id, "state" => "in_work"}}} =
             call_tool(WorkOrder, ctx.supplier, %{})
  end

  test "answers unauthenticated for a scope without a token", ctx do
    assert {:error, %{"code" => "unauthenticated"}} =
             call_tool(WorkOrder, unauthenticated_scope(ctx), %{})
  end
end
