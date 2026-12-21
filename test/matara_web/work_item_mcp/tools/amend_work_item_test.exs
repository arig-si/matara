defmodule MataraWeb.WorkItemMcp.Tools.AmendWorkItemTest do
  use MataraWeb.WorkItemMcpCase, async: true

  alias MataraWeb.WorkItemMcp.Tools.AmendWorkItem

  setup do
    supplier_fixture()
  end

  test "amends a Work Item the supplier pushed back on", ctx do
    child_id = child_fixture(ctx)

    {:ok, _} =
      call_tool(MataraWeb.WorkItemMcp.Tools.PushBack, worker(child_id), %{"reasons" => "Unclear."})

    assert {:ok, %{"id" => ^child_id, "state" => "in_handoff", "title" => "Build well"}} =
             call_tool(AmendWorkItem, ctx.supplier, %{
               "work_item_id" => child_id,
               "reply" => "Clarified.",
               "title" => "Build well"
             })
  end

  test "its schema requires a Work Item id and a reply" do
    assert {:error, [_ | _]} =
             AmendWorkItem.mcp_schema(%{"work_item_id" => "bad", "reply" => "R"})

    assert {:error, [_ | _]} =
             AmendWorkItem.mcp_schema(%{"work_item_id" => "wi_01h2xcejqtf2nbrexx3vqjhp41"})
  end
end
