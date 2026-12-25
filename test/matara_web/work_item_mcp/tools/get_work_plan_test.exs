defmodule MataraWeb.WorkItemMcp.Tools.GetWorkPlanTest do
  use MataraWeb.WorkItemMcpCase, async: true

  alias MataraWeb.WorkItemMcp.Tools.CreateWorkItem
  alias MataraWeb.WorkItemMcp.Tools.GetWorkPlan
  alias MataraWeb.WorkItemMcp.Tools.UpsertWorkPlan

  setup do
    supplier_fixture()
  end

  test "has no parts before the Worker adds Work Parts", ctx do
    assert {:ok, %{"parts" => []}} = call_tool(GetWorkPlan, ctx.supplier, %{})
  end

  test "reads the Work Plan of a Work Item the caller sent", ctx do
    args = %{
      "supplier" => "build",
      "title" => "Build",
      "request" => "Build it.",
      "acceptance" => "It builds.",
      "budget_nano" => 100
    }

    {:ok, %{"id" => child_id}} = call_tool(CreateWorkItem, ctx.supplier, args)
    sent = %{"work_item_id" => child_id}

    assert {:ok, %{"parts" => []}} = call_tool(GetWorkPlan, ctx.supplier, sent)

    part = %{"key" => "api", "title" => "Write the API", "state" => "done"}
    {:ok, _} = call_tool(UpsertWorkPlan, worker(child_id), %{"parts" => [part]})

    assert {:ok, %{"parts" => [%{"key" => "api", "state" => "done", "depends_on" => []}]}} =
             call_tool(GetWorkPlan, ctx.supplier, sent)
  end

  test "says so for a Work Item whose Work Plan the caller cannot read", ctx do
    child_id = child_fixture(ctx)
    missing_id = to_string(Matara.Ids.new_work_item_id())

    for {scope, id} <- [{worker(child_id), ctx.item_id}, {ctx.supplier, missing_id}] do
      assert {:error, %{"code" => "rule", "message" => message}} =
               call_tool(GetWorkPlan, scope, %{"work_item_id" => id})

      assert message == "Work Item #{id} has no Work Plan you can read."
    end
  end
end
