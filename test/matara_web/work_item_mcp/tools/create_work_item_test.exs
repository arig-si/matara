defmodule MataraWeb.WorkItemMcp.Tools.CreateWorkItemTest do
  use MataraWeb.WorkItemMcpCase, async: true

  alias MataraWeb.WorkItemMcp.Tools.CreateWorkItem
  alias MataraWeb.WorkItemMcp.Tools.UpsertWorkPlan

  setup do
    supplier_fixture()
  end

  test "creates a child Work Item from the budget", ctx do
    args = %{
      "supplier" => "build",
      "title" => "Build",
      "request" => "Build it.",
      "acceptance" => "It builds.",
      "budget_nano" => 250_000_000,
      "attachments" => [%{"label" => "Spec", "url" => "https://example.com/spec"}]
    }

    item_id = ctx.item_id

    assert {:ok,
            %{
              "id" => "wi_" <> _,
              "parent_id" => ^item_id,
              "state" => "in_handoff",
              "budget_nano" => 250_000_000,
              "attachments" => [%{"label" => "Spec", "url" => "https://example.com/spec"}]
            }} = call_tool(CreateWorkItem, ctx.supplier, args)
  end

  test "takes the key of one of the caller's Work Parts", ctx do
    parts = [%{"key" => "core", "title" => "Core"}]
    {:ok, _} = call_tool(UpsertWorkPlan, ctx.supplier, %{"parts" => parts})

    args = %{
      "supplier" => "build",
      "title" => "Build",
      "request" => "Build it.",
      "acceptance" => "It builds.",
      "budget_nano" => 100
    }

    assert {:error, %{"code" => "rule", "message" => message}} =
             call_tool(CreateWorkItem, ctx.supplier, Map.put(args, "work_part", "cor"))

    assert message ==
             "Your Work Plan has no Work Part with key cor. It has core. Use one of them, " <>
               "add a new one with upsert_work_plan first, or leave work_part out."

    assert {:ok, %{"id" => "wi_" <> _}} =
             call_tool(CreateWorkItem, ctx.supplier, Map.put(args, "work_part", "core"))
  end

  test "its schema requires a positive safe integer budget" do
    args = %{"supplier" => "build", "title" => "T", "request" => "R", "acceptance" => "A"}

    for budget <- [0, "100", 10.5, 9_007_199_254_740_992] do
      assert {:error, [_ | _]} = CreateWorkItem.mcp_schema(Map.put(args, "budget_nano", budget))
    end
  end

  test "names the field the Work Item refuses", ctx do
    args = %{
      "supplier" => "build",
      "title" => "",
      "request" => "Build it.",
      "acceptance" => "It builds.",
      "budget_nano" => 100
    }

    assert {:error, %{"code" => "invalid_input", "fields" => %{"title" => [_]}}} =
             call_tool(CreateWorkItem, ctx.supplier, args)
  end
end
