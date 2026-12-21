defmodule MataraWeb.WorkItemMcp.Tools.PushBackTest do
  use MataraWeb.WorkItemMcpCase, async: true

  alias MataraWeb.WorkItemMcp.Tools.PushBack

  setup do
    supplier_fixture()
  end

  test "pushes back on a Work Item in handoff" do
    ctx = supplier_fixture()
    child_id = child_fixture(ctx)

    assert {:ok, %{"id" => ^child_id, "state" => "pushed_back", "push_back_count" => 1}} =
             call_tool(PushBack, worker(child_id), %{"reasons" => "Unclear."})
  end

  test "refuses a Work Item that is in work", ctx do
    assert {:error, %{"code" => "rule"}} =
             call_tool(PushBack, ctx.supplier, %{"reasons" => "Too late."})
  end

  test "its schema requires the reasons" do
    assert {:error, [_ | _]} = PushBack.mcp_schema(%{})
  end
end
