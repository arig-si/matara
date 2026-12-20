defmodule MataraWeb.Rest.V1.StationGroupControllerTest do
  use MataraWeb.ConnCase, async: true

  import OpenApiSpex.TestAssertions

  @create_attrs %{"name" => "packing"}
  @update_attrs %{"position" => 2}
  @invalid_attrs %{"name" => nil, "position" => -1}

  setup :register_and_authorize_owner
  setup :create_floor

  describe "index" do
    test "lists the top station_group", %{conn: conn, revision: revision} do
      conn = get(conn, ~p"/rest/v1/revisions/#{revision}/station-groups")
      assert [%{"parent_group_id" => nil}] = json_response(conn, 200)["data"]
      assert_operation_response(conn, "list_groups")
    end
  end

  describe "create station_group" do
    test "renders station_group when data is valid", %{conn: conn, revision: revision, top: top} do
      attrs = Map.put(@create_attrs, "parent_group_id", top)
      conn = post(conn, ~p"/rest/v1/revisions/#{revision}/station-groups", JSON.encode!(attrs))

      assert %{"name" => "packing", "parent_group_id" => ^top} =
               json_response(conn, 201)["data"]

      assert_operation_response(conn, "create_group")
    end

    test "renders errors when data is invalid", %{conn: conn, revision: revision} do
      conn =
        post(
          conn,
          ~p"/rest/v1/revisions/#{revision}/station-groups",
          JSON.encode!(@invalid_attrs)
        )

      assert json_response(conn, 422)["errors"] != %{}
    end
  end

  describe "update station_group" do
    setup [:create_station_group]

    test "renders station_group when data is valid", %{conn: conn, station_group: id} do
      conn = patch(conn, ~p"/rest/v1/station-groups/#{id}", JSON.encode!(@update_attrs))
      assert %{"id" => ^id, "position" => 2} = json_response(conn, 200)["data"]
      assert_operation_response(conn, "update_group")
    end

    test "renders errors when data is invalid", %{conn: conn, station_group: id} do
      conn = patch(conn, ~p"/rest/v1/station-groups/#{id}", JSON.encode!(@invalid_attrs))
      assert json_response(conn, 422)["errors"] != %{}
    end
  end

  describe "delete station_group" do
    setup [:create_station_group]

    test "deletes chosen station_group", %{conn: conn, revision: revision, station_group: id} do
      conn = delete(conn, ~p"/rest/v1/station-groups/#{id}")
      assert json_response(conn, 200)["data"]["id"] == id
      assert_operation_response(conn, "delete_group")

      conn = get(conn, ~p"/rest/v1/revisions/#{revision}/station-groups")
      refute Enum.any?(json_response(conn, 200)["data"], &(&1["id"] == id))
    end
  end

  defp create_floor(%{scope: scope}) do
    floor = floor_fixture()
    {:ok, %{data: [top]}} = Matara.Revisions.list_groups(scope, floor.default_revision_id, %{})
    %{revision: floor.default_revision_id, top: top.id}
  end

  defp create_station_group(%{scope: scope, revision: revision, top: top}) do
    {:ok, group} =
      Matara.Revisions.create_group(scope, %{
        "revision_id" => revision,
        "name" => "packing",
        "parent_group_id" => top
      })

    %{station_group: to_string(group.id)}
  end
end
