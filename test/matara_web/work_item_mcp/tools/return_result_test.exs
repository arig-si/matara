defmodule MataraWeb.WorkItemMcp.Tools.ReturnResultTest do
  use MataraWeb.WorkItemMcpCase, async: true

  alias MataraWeb.WorkItemMcp.Tools.ReturnResult
  alias MataraWeb.WorkItemMcp.Tools.UpsertWorkPlan

  setup do
    supplier_fixture()
  end

  test "returns the result to the customer", ctx do
    item_id = ctx.item_id

    assert {:ok, %{"id" => ^item_id, "state" => "in_review", "result" => "Ready."}} =
             call_tool(ReturnResult, ctx.supplier, %{"result" => "Ready."})
  end

  test "waits until every Work Part is done or cancelled", ctx do
    parts = [%{"key" => "build", "title" => "Build"}, %{"key" => "docs", "title" => "Docs"}]
    {:ok, _} = call_tool(UpsertWorkPlan, ctx.supplier, %{"parts" => parts})

    assert {:error, %{"message" => message}} =
             call_tool(ReturnResult, ctx.supplier, %{"result" => "Ready."})

    assert message ==
             "These Work Parts are not done or cancelled: build, docs. Update them with upsert_work_plan, then call return_result again."

    ended = [%{"key" => "build", "state" => "done"}, %{"key" => "docs", "state" => "cancelled"}]
    {:ok, _} = call_tool(UpsertWorkPlan, ctx.supplier, %{"parts" => ended})

    assert {:ok, %{"state" => "in_review"}} =
             call_tool(ReturnResult, ctx.supplier, %{"result" => "Ready."})
  end

  test "its schema requires the result" do
    assert {:error, [_ | _]} = ReturnResult.mcp_schema(%{})
  end
end
