defmodule MataraWeb.Rest.V1.UserControllerTest do
  use MataraWeb.ConnCase, async: true

  import Matara.AcceptanceFixtures
  import OpenApiSpex.TestAssertions

  alias Matara.Accounts

  @create_attrs %{"email" => "new-user@example.com", "role" => "member"}

  setup :register_and_authorize_owner

  describe "index" do
    test "lists all users a page at a time", %{conn: conn, scope: scope, token: token} do
      owner_id = scope.user.id
      admin_id = user(:admin).id

      conn = get(conn, ~p"/rest/v1/users?limit=1")

      assert %{"data" => [%{"id" => ^owner_id}], "next_after" => ^owner_id} =
               json_response(conn, 200)

      assert_operation_response(conn, "list_users")

      conn = get(authorize(build_conn(), token), ~p"/rest/v1/users?limit=1&after=#{owner_id}")

      assert %{"data" => [%{"id" => ^admin_id, "role" => "admin"}], "next_after" => nil} =
               json_response(conn, 200)
    end

    test "renders forbidden for an Admin" do
      conn = authorize(build_conn(), user_token(user(:admin)).token)
      assert json_response(get(conn, ~p"/rest/v1/users"), 403)
    end
  end

  describe "create user" do
    test "renders user when data is valid", %{conn: conn} do
      conn = post(conn, ~p"/rest/v1/users", JSON.encode!(@create_attrs))

      assert %{"id" => id, "email" => email, "role" => "member", "password" => password} =
               json_response(conn, 201)["data"]

      assert_operation_response(conn, "create_user")

      assert %{id: ^id, confirmed_at: %DateTime{}} =
               Accounts.get_user_by_email_and_password(email, password)
    end

    test "renders a viewer when no role is given", %{conn: conn} do
      conn = post(conn, ~p"/rest/v1/users", JSON.encode!(%{"email" => "viewer@example.com"}))
      assert %{"role" => "viewer"} = json_response(conn, 201)["data"]
    end

    test "renders errors when data is invalid", %{conn: conn, scope: scope} do
      attrs = %{@create_attrs | "email" => scope.user.email}
      conn = post(conn, ~p"/rest/v1/users", JSON.encode!(attrs))
      assert json_response(conn, 422)["errors"] != %{}
    end

    test "renders forbidden for an Admin" do
      conn = authorize(build_conn(), user_token(user(:admin)).token)
      assert json_response(post(conn, ~p"/rest/v1/users", JSON.encode!(@create_attrs)), 403)
    end
  end

  describe "show user" do
    setup [:create_member]

    test "renders user", %{member: member} do
      conn = authorize(build_conn(), user_token(user(:admin)).token)
      conn = get(conn, ~p"/rest/v1/users/#{member.id}")

      assert %{"id" => id, "email" => email, "role" => "member"} =
               json_response(conn, 200)["data"]

      assert {id, email} == {member.id, member.email}
      assert_operation_response(conn, "get_user")
    end

    test "renders not found for another user to a member", %{member: member, scope: scope} do
      conn = authorize(build_conn(), user_token(member).token)
      assert json_response(get(conn, ~p"/rest/v1/users/#{member.id}"), 200)
      assert_error_sent 404, fn -> get(conn, ~p"/rest/v1/users/#{scope.user.id}") end
    end
  end

  defp create_member(_), do: %{member: user(:member)}
end
