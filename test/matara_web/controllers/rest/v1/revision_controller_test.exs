defmodule MataraWeb.Rest.V1.RevisionControllerTest do
  use MataraWeb.ConnCase, async: true

  import OpenApiSpex.TestAssertions

  @update_attrs %{"handoff_rounds" => 5, "runtime" => %{"docker" => %{"image" => "example/r:1"}}}
  @invalid_attrs %{"handoff_rounds" => -1}

  setup :register_and_authorize_owner

  describe "index" do
    setup [:create_floor]

    test "lists all revisions of a floor", %{conn: conn, floor: floor} do
      conn = get(conn, ~p"/rest/v1/floors/#{floor.id}/revisions")
      assert [%{"id" => id, "number" => 1}] = json_response(conn, 200)["data"]
      assert id == to_string(floor.default_revision_id)
      assert_operation_response(conn, "list_revisions")
    end
  end

  describe "update revision" do
    setup [:create_floor]

    test "renders revision when data is valid", %{conn: conn, floor: floor} do
      id = to_string(floor.default_revision_id)
      conn = patch(conn, ~p"/rest/v1/revisions/#{id}", JSON.encode!(@update_attrs))

      assert %{"id" => ^id, "handoff_rounds" => 5, "runtime" => %{"docker" => _}} =
               json_response(conn, 200)["data"]

      assert_operation_response(conn, "update_revision")
    end

    test "renders errors when data is invalid", %{conn: conn, floor: floor} do
      conn =
        patch(
          conn,
          ~p"/rest/v1/revisions/#{floor.default_revision_id}",
          JSON.encode!(@invalid_attrs)
        )

      assert json_response(conn, 422)["errors"] != %{}
    end
  end

  describe "fork revision" do
    setup [:create_floor]

    test "renders the new revision", %{conn: conn, floor: floor} do
      conn = post(conn, ~p"/rest/v1/revisions/#{floor.default_revision_id}/fork", "{}")
      assert %{"number" => 2, "frozen" => false} = json_response(conn, 201)["data"]
      assert_operation_response(conn, "fork_revision")
    end
  end

  describe "extension references" do
    setup [:create_floor]

    test "lists all extension references", %{conn: conn, floor: floor} do
      conn = get(conn, ~p"/rest/v1/revisions/#{floor.default_revision_id}/extension-references")
      assert json_response(conn, 200)["data"] == []
      assert_operation_response(conn, "list_extension_references")
    end
  end

  describe "secret references" do
    setup [:create_floor]

    test "lists all secret references", %{conn: conn, floor: floor} do
      conn = get(conn, ~p"/rest/v1/revisions/#{floor.default_revision_id}/secret-references")
      assert json_response(conn, 200)["data"] == []
      assert_operation_response(conn, "list_secret_references")
    end
  end

  defp create_floor(_), do: %{floor: floor_fixture()}
end
