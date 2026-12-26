defmodule MataraWeb.Rest.V1.TokenControllerTest do
  use MataraWeb.ConnCase, async: true

  import Matara.AcceptanceFixtures
  import Matara.WorkbenchProvidersFixtures
  import OpenApiSpex.TestAssertions

  alias Matara.Access
  alias Matara.Access.Principal
  alias Matara.Access.Scope
  alias Matara.Access.Tokens
  alias Matara.WorkbenchProviders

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

    test "revokes the user's other bearer tokens", %{conn: conn, token: owner} do
      viewer = user(:viewer)
      attrs = %{"kind" => "user", "subject_id" => viewer.id}

      conn = post(conn, ~p"/rest/v1/tokens", JSON.encode!(attrs))
      assert %{"id" => previous_id, "token" => previous} = json_response(conn, 201)["data"]
      legacy = user_token(viewer)
      :ok = Tokens.subscribe(previous_id)
      :ok = Tokens.subscribe(legacy.id)

      conn = post(authorize(build_conn(), owner), ~p"/rest/v1/tokens", JSON.encode!(attrs))
      assert %{"token" => replacement} = json_response(conn, 201)["data"]
      assert_receive :token_revoked
      assert_receive :token_revoked

      for {token, status} <- [{previous, 401}, {legacy.token, 401}, {replacement, 200}] do
        conn = get(authorize(build_conn(), token), ~p"/rest/v1/users/#{viewer.id}")
        assert json_response(conn, status)
      end
    end

    test "renders forbidden for an Admin" do
      attrs = %{"kind" => "user", "subject_id" => user(:viewer).id}
      conn = authorize(build_conn(), user_token(user(:admin)).token)
      assert json_response(post(conn, ~p"/rest/v1/tokens", JSON.encode!(attrs)), 403)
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

    test "renders errors for an unsupported principal", %{conn: conn} do
      {:ok, %{id: id}} = Access.create_token(%{principal: %Principal{kind: "robot", id: "r2"}})

      conn = delete(conn, ~p"/rest/v1/tokens/#{id}")
      assert %{"id" => [_]} = json_response(conn, 422)["errors"]
    end
  end

  describe "delete workbench provider token" do
    setup [:create_workbench_provider_token]

    test "deletes chosen token", %{conn: conn, provider: provider, provider_token: %{id: id}} do
      conn = delete(conn, ~p"/rest/v1/tokens/#{id}")

      assert json_response(conn, 200)["data"] ==
               %{
                 "id" => id,
                 "kind" => "workbench_provider",
                 "subject_id" => to_string(provider.id)
               }

      assert_operation_response(conn, "revoke_token")
    end

    test "renders forbidden for an Admin", %{provider_token: %{id: id}} do
      conn = authorize(build_conn(), user_token(user(:admin)).token)
      assert json_response(delete(conn, ~p"/rest/v1/tokens/#{id}"), 403)
      assert {:ok, _} = Tokens.fetch(Scope.system(), id)
    end
  end

  defp create_workbench_provider_token(%{scope: scope}) do
    provider = workbench_provider_fixture(scope)

    {:ok, token} =
      WorkbenchProviders.create_workbench_provider_token(scope, provider, %{"name" => "home-gpu"})

    %{provider: provider, provider_token: token}
  end

  defp create_token(_) do
    viewer = user(:viewer)
    %{viewer: viewer, revoked: user_token(viewer)}
  end
end
