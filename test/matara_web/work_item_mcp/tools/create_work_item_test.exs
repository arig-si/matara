defmodule MataraWeb.WorkItemMcp.Tools.CreateWorkItemTest do
  use MataraWeb.WorkItemMcpCase, async: true

  alias MataraWeb.WorkItemMcp.Tools.CreateWorkItem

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

  test "its schema refuses a budget that is not a positive integer" do
    args = %{"supplier" => "build", "title" => "T", "request" => "R", "acceptance" => "A"}

    for budget <- [0, "100", 10.5] do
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
