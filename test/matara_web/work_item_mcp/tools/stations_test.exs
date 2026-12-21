defmodule MataraWeb.WorkItemMcp.Tools.StationsTest do
  use MataraWeb.WorkItemMcpCase, async: true

  alias MataraWeb.WorkItemMcp.Tools.Stations

  setup do
    supplier_fixture()
  end

  test "lists the Stations the Work Item sends to ", ctx do
    assert {:ok, %{"data" => [%{"name" => "build", "profiles" => profiles} = station]}} =
             call_tool(Stations, ctx.supplier, %{})

    assert is_list(profiles)
    assert Map.has_key?(station, "id")
    refute Map.has_key?(station, "load")
  end
end
