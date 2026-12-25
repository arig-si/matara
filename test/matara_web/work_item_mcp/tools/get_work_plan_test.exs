defmodule MataraWeb.WorkItemMcp.Tools.GetWorkPlanTest do
  use MataraWeb.WorkItemMcpCase, async: true

  alias MataraWeb.WorkItemMcp.Tools.GetWorkPlan

  setup do
    supplier_fixture()
  end

  test "has no parts before the Worker adds Work Parts", ctx do
    assert {:ok, %{"parts" => []}} = call_tool(GetWorkPlan, ctx.supplier, %{})
  end
end
