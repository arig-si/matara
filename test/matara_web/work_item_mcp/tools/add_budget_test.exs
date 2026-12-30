defmodule MataraWeb.WorkItemMcp.Tools.AddBudgetTest do
  use MataraWeb.WorkItemMcpCase, async: true

  alias MataraWeb.WorkItemMcp.Tools.AddBudget

  setup do
    supplier_fixture()
  end

  test "moves budget to a Work Item the supplier created", ctx do
    child_id = child_fixture(ctx)

    assert {:ok, %{"id" => ^child_id, "budget_nano" => 130_000_000}} =
             call_tool(AddBudget, ctx.supplier, %{
               "work_item_id" => child_id,
               "amount_nano" => 30_000_000
             })
  end

  test "its schema requires a positive safe integer amount" do
    id = "wi_01h2xcejqtf2nbrexx3vqjhp41"

    for amount <- [0, -1, "5", 0.5, 9_007_199_254_740_992] do
      assert {:error, [_ | _]} =
               AddBudget.mcp_schema(%{"work_item_id" => id, "amount_nano" => amount})
    end
  end
end
