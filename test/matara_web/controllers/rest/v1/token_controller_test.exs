defmodule MataraWeb.Rest.V1.TokenControllerTest do
  use MataraWeb.ConnCase, async: true

  import Matara.AcceptanceFixtures
  import OpenApiSpex.TestAssertions

  @invalid_attrs %{"kind" => nil}

  setup :register_and_authorize_owner

  describe "create token" do
    test "renders token when data is valid", %{conn: conn} do
      viewer = user(:viewer)
      attrs = %{"kind" => "user", "subject_id" => viewer.id}

      conn = post(conn, ~p"/rest/v1/tokens", JSON.encode!(attrs))
      assert %{"id" => _, "token" => token} = json_response(conn, 201)["data"]
      assert_operation_response(conn, "issue_token")

      conn = get(authorize(build_conn(), token), ~p"/rest/v1/users/#{viewer.id}")
      assert json_response(conn, 200)["data"]["id"] == viewer.id
    end

    test "renders errors when data is invalid", %{conn: conn} do
      conn = post(conn, ~p"/rest/v1/tokens", JSON.encode!(@invalid_attrs))
      assert json_response(conn, 422)["errors"] != %{}
    end
  end

  describe "delete token" do
    setup [:create_token]

    test "deletes chosen token", %{conn: conn, viewer: viewer, revoked: %{id: id, token: token}} do
      conn = delete(conn, ~p"/rest/v1/tokens/#{id}")

      assert %{"id" => ^id, "kind" => "user", "subject_id" => subject_id} =
               json_response(conn, 200)["data"]

      assert subject_id == viewer.id
      assert_operation_response(conn, "revoke_token")

      conn = get(authorize(build_conn(), token), ~p"/rest/v1/floors")
      assert get_resp_header(conn, "www-authenticate") == ["Bearer"]
      assert json_response(conn, 401)
    end

    test "renders not found for a revoked token", %{conn: conn, revoked: %{id: id}} do
      conn = delete(conn, ~p"/rest/v1/tokens/#{id}")
      assert json_response(conn, 200)

      conn = delete(conn, ~p"/rest/v1/tokens/#{id}")
      assert json_response(conn, 404)
    end
  end

  defp create_token(_) do
    viewer = user(:viewer)
    %{viewer: viewer, revoked: user_token(viewer)}
  end
end
