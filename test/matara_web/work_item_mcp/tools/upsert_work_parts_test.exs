defmodule MataraWeb.WorkItemMcp.Tools.UpsertWorkPartsTest do
  use MataraWeb.WorkItemMcpCase, async: true

  alias MataraWeb.WorkItemMcp.Tools.ListWorkParts
  alias MataraWeb.WorkItemMcp.Tools.UpsertWorkParts

  setup do
    supplier_fixture()
  end

  test "creates and updates Work Parts and answers like list_work_parts", ctx do
    parts = [
      %{"key" => "core", "title" => "Prove the core idea"},
      %{"key" => "build", "title" => "Build on it", "depends_on" => ["core"]}
    ]

    assert {:ok, %{"data" => [_, _]}} =
             call_tool(UpsertWorkParts, ctx.supplier, %{"parts" => parts})

    assert {:ok, answer} =
             call_tool(UpsertWorkParts, ctx.supplier, %{
               "parts" => [%{"key" => "core", "state" => "done"}]
             })

    assert answer == %{
             "data" => [
               %{
                 "key" => "core",
                 "title" => "Prove the core idea",
                 "state" => "done",
                 "depends_on" => []
               },
               %{
                 "key" => "build",
                 "title" => "Build on it",
                 "state" => "planned",
                 "depends_on" => ["core"]
               }
             ]
           }

    assert {:ok, ^answer} = call_tool(ListWorkParts, ctx.supplier, %{})
  end

  test "names the field it refuses", ctx do
    parts = [%{"key" => "core", "title" => "Core"}, %{"key" => "build", "title" => ""}]

    assert {:error, %{"code" => "invalid_input", "fields" => %{"parts[1].title" => [_]}}} =
             call_tool(UpsertWorkParts, ctx.supplier, %{"parts" => parts})
  end

  test "its schema requires the parts and their keys and knows the states" do
    for args <- [
          %{},
          %{"parts" => [%{"title" => "Core"}]},
          %{"parts" => [%{"key" => "core", "state" => "finished"}]}
        ] do
      assert {:error, [_ | _]} = UpsertWorkParts.mcp_schema(args)
    end
  end
end
