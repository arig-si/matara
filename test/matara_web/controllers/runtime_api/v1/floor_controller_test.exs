defmodule MataraWeb.RuntimeApi.V1.FloorControllerTest do
  use MataraWeb.ConnCase, async: true

  import OpenApiSpex.TestAssertions

  setup :register_and_authorize_runtime

  describe "index" do
    test "lists all floors of the installation", %{conn: conn} do
      ids = Enum.map([floor_fixture("One"), floor_fixture("Two")], &to_string(&1.id))

      conn = get(conn, ~p"/runtime/v1/floors")
      assert Enum.map(json_response(conn, 200)["data"], & &1["id"]) == ids
      assert_operation_response(conn, "list_runtime_floors")
    end
  end
end
