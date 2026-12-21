defmodule MataraWeb.WorkItemMcp.Tools.RetryTest do
  use MataraWeb.WorkItemMcpCase, async: true

  alias MataraWeb.WorkItemMcp.Tools.Retry

  setup do
    supplier_fixture()
  end

  test "its schema takes a Work Item id and an optional reason" do
    assert {:ok, _} = Retry.mcp_schema(%{"work_item_id" => "wi_01h2xcejqtf2nbrexx3vqjhp41"})
    assert {:error, [_ | _]} = Retry.mcp_schema(%{"work_item_id" => "bad"})
  end

  test "refuses a Work Item that is not blocked", ctx do
    child_id = child_fixture(ctx)

    assert {:error, %{"code" => code}} =
             call_tool(Retry, ctx.supplier, %{"work_item_id" => child_id})

    assert code in ["rule", "conflict"]
  end
end
