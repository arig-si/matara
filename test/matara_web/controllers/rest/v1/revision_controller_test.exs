defmodule MataraWeb.Rest.V1.RevisionControllerTest do
  use MataraWeb.ConnCase, async: true

  import OpenApiSpex.TestAssertions

  setup :register_and_authorize_owner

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
