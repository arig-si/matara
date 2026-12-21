defmodule MataraWeb.WorkItemMcp.Tools.WorkItemTest do
  use MataraWeb.WorkItemMcpCase, async: true

  alias MataraWeb.WorkItemMcp.Tools.WorkItem

  setup do
    supplier_fixture()
  end

  test "answers the Work Item with its request", ctx do
    item_id = ctx.item_id

    assert {:ok,
            %{
              "id" => ^item_id,
              "state" => "in_work",
              "title" => "Delivery",
              "request" => "Prepare the delivery.",
              "budget_nano" => 1_000_000_000,
              "attachments" => []
            }} = call_tool(WorkItem, ctx.supplier, %{})
  end

  test "answers unauthenticated for a scope without a token", ctx do
    assert {:error, %{"code" => "unauthenticated"}} =
             call_tool(WorkItem, unauthenticated_scope(ctx), %{})
  end
end
