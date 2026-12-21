defmodule MataraWeb.WorkItemMcp.Tools.CreateRepositoryTest do
  use MataraWeb.WorkItemMcpCase, async: true

  alias MataraWeb.WorkItemMcp.Tools.CreateRepository

  setup do
    supplier_fixture()
  end

  test "creates a Repository and gives its clone URL", ctx do
    order_id = ctx.order_id

    assert {:ok,
            %{
              "id" => _,
              "work_order_id" => ^order_id,
              "name" => "app",
              "deliverable" => true,
              "clone_url" => clone_url
            }} =
             call_tool(CreateRepository, ctx.supplier, %{"name" => "app", "deliverable" => true})

    assert clone_url =~ "app"
  end

  test "names the field the Repository refuses", ctx do
    assert {:error, %{"code" => "invalid_input", "fields" => %{"name" => [_]}}} =
             call_tool(CreateRepository, ctx.supplier, %{"name" => "not valid"})
  end
end
