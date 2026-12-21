defmodule MataraWeb.WorkItemMcp.Tools.BudgetTest do
  use MataraWeb.WorkItemMcpCase, async: true

  alias MataraWeb.WorkItemMcp.Tools.Budget

  setup do
    supplier_fixture()
  end

  test "answers the allocation with the children", ctx do
    child_id = child_fixture(ctx)

    assert {:ok,
            %{
              "budget_nano" => 1_000_000_000,
              "spent_nano" => 0,
              "held_nano" => 100_000_000,
              "unallocated_nano" => 900_000_000,
              "children" => [%{"id" => ^child_id, "budget_nano" => 100_000_000}]
            }} = call_tool(Budget, ctx.supplier, %{})
  end

  test "answers unauthenticated for a scope without a token", ctx do
    assert {:error, %{"code" => "unauthenticated"}} =
             call_tool(Budget, unauthenticated_scope(ctx), %{})
  end
end
