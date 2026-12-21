defmodule MataraWeb.RuntimeApi.V1.StationControllerTest do
  use MataraWeb.ConnCase, async: true

  import OpenApiSpex.TestAssertions

  alias Matara.Revisions

  setup :register_and_authorize_runtime

  describe "show" do
    test "renders the Station without its MCP server headers", %{conn: conn, scope: scope} do
      floor = floor_fixture()
      {:ok, %{data: [station]}} = Revisions.list_stations(scope, floor.default_revision_id, %{})

      conn = get(conn, ~p"/runtime/v1/stations/#{station.id}")

      assert %{"id" => id, "mcp_server_names" => []} = data = json_response(conn, 200)["data"]
      assert id == station.id
      refute Map.has_key?(data, "mcp_servers")
      assert_operation_response(conn, "get_runtime_station")
    end

    test "renders not found for an unknown Station", %{conn: conn} do
      conn = get(conn, ~p"/runtime/v1/stations/#{Ecto.UUID.generate()}")
      assert json_response(conn, 404)
    end
  end
end
