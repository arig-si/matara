defmodule MataraWeb.WorkItemMcp.Tools.ListWorkPartsTest do
  use MataraWeb.WorkItemMcpCase, async: true

  alias MataraWeb.WorkItemMcp.Tools.ListWorkParts

  setup do
    supplier_fixture()
  end

  test "lists nothing before the Worker adds Work Parts", ctx do
    assert {:ok, %{"data" => []}} = call_tool(ListWorkParts, ctx.supplier, %{})
  end
end
