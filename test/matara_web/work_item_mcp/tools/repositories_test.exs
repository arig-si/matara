defmodule MataraWeb.WorkItemMcp.Tools.RepositoriesTest do
  use MataraWeb.WorkItemMcpCase, async: true

  alias MataraWeb.WorkItemMcp.Tools.Repositories

  setup do
    supplier_fixture()
  end

  test "lists the Repositories of the Work Order with clone URLs", ctx do
    {:ok, _} =
      call_tool(MataraWeb.WorkItemMcp.Tools.CreateRepository, ctx.supplier, %{"name" => "app"})

    assert {:ok, %{"data" => [%{"name" => "app", "deliverable" => false, "clone_url" => _}]}} =
             call_tool(Repositories, ctx.supplier, %{})
  end

  test "answers unauthenticated for a scope without a token", ctx do
    assert {:error, %{"code" => "unauthenticated"}} =
             call_tool(Repositories, unauthenticated_scope(ctx), %{})
  end
end
