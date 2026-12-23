defmodule MataraWeb.RuntimeApi.V1.RevisionControllerTest do
  use MataraWeb.ConnCase, async: true

  import OpenApiSpex.TestAssertions

  alias Matara.Ids

  setup :register_and_authorize_runtime

  describe "show" do
    test "renders the Revision", %{conn: conn} do
      floor = floor_fixture()

      conn = get(conn, ~p"/runtime/v1/revisions/#{floor.default_revision_id}")

      assert %{"id" => id, "runtime" => %{}} = json_response(conn, 200)["data"]
      assert id == to_string(floor.default_revision_id)
      assert_operation_response(conn, "get_runtime_revision")
    end

    test "renders not found for an unknown Revision", %{conn: conn} do
      conn = get(conn, ~p"/runtime/v1/revisions/#{Ids.new_revision_id()}")
      assert json_response(conn, 404)
    end
  end
end
