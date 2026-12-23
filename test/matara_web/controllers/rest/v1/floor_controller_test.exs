defmodule MataraWeb.Rest.V1.FloorControllerTest do
  use MataraWeb.ConnCase, async: true

  import OpenApiSpex.TestAssertions

  @create_attrs %{"name" => "Deliveries"}
  @update_attrs %{"name" => "Returns"}
  @invalid_attrs %{"name" => nil}

  setup :register_and_authorize_owner

  describe "index" do
    test "lists all floors", %{conn: conn} do
      conn = get(conn, ~p"/rest/v1/floors")
      assert json_response(conn, 200)["data"] == []
      assert_operation_response(conn, "list_floors")
    end
  end

  describe "create floor" do
    test "renders floor when data is valid", %{conn: conn, token: token} do
      conn = post(conn, ~p"/rest/v1/floors", JSON.encode!(@create_attrs))
      assert %{"id" => id} = json_response(conn, 201)["data"]
      assert_operation_response(conn, "create_floor")

      conn = get(authorize(build_conn(), token), ~p"/rest/v1/floors")

      assert [%{"id" => ^id, "name" => "Deliveries", "top_group_name" => "deliveries"}] =
               json_response(conn, 200)["data"]
    end

    test "renders errors when data is invalid", %{conn: conn} do
      conn = post(conn, ~p"/rest/v1/floors", JSON.encode!(@invalid_attrs))
      assert json_response(conn, 422)["errors"] != %{}
    end
  end

  describe "update floor" do
    setup [:create_floor]

    test "renders floor when data is valid", %{conn: conn, floor: %{id: id}} do
      conn = patch(conn, ~p"/rest/v1/floors/#{id}", JSON.encode!(@update_attrs))
      id = to_string(id)
      assert %{"id" => ^id, "name" => "Returns"} = json_response(conn, 200)["data"]
      assert_operation_response(conn, "rename_floor")
    end

    test "renders errors when data is invalid", %{conn: conn, floor: floor} do
      conn = patch(conn, ~p"/rest/v1/floors/#{floor.id}", JSON.encode!(@invalid_attrs))
      assert json_response(conn, 422)["errors"] != %{}
    end
  end

  describe "delete floor" do
    setup [:create_floor]

    test "deletes chosen floor", %{conn: conn, floor: floor} do
      conn = delete(conn, ~p"/rest/v1/floors/#{floor.id}")
      assert json_response(conn, 200)["data"]["id"] == to_string(floor.id)
      assert_operation_response(conn, "delete_floor")

      conn = get(conn, ~p"/rest/v1/floors")
      assert json_response(conn, 200)["data"] == []
    end
  end

  defp create_floor(_), do: %{floor: floor_fixture()}
end
