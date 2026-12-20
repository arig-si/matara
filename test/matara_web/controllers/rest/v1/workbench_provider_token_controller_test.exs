defmodule MataraWeb.Rest.V1.WorkbenchProviderTokenControllerTest do
  use MataraWeb.ConnCase, async: true

  import Matara.AcceptanceFixtures
  import Matara.WorkbenchProvidersFixtures
  import OpenApiSpex.TestAssertions

  alias Matara.WorkbenchProviders

  @create_attrs %{"name" => "home-gpu"}
  @invalid_attrs %{"name" => ""}

  setup :register_and_authorize_owner

  describe "index" do
    setup [:create_workbench_provider, :create_token]

    test "lists all tokens without their values", %{
      conn: conn,
      workbench_provider: provider,
      workbench_provider_token: token
    } do
      conn = get(conn, ~p"/rest/v1/workbench-providers/#{provider.id}/tokens")

      assert [%{"id" => id, "name" => "home-gpu"} = listed] = json_response(conn, 200)["data"]
      assert id == token.id
      refute Map.has_key?(listed, "token")
      assert_operation_response(conn, "list_workbench_provider_tokens")
    end

    test "renders forbidden for an Admin", %{workbench_provider: provider} do
      conn = authorize(build_conn(), user_token(user(:admin)).token)

      assert_error_sent 403, fn ->
        get(conn, ~p"/rest/v1/workbench-providers/#{provider.id}/tokens")
      end
    end
  end

  describe "create token" do
    setup [:create_workbench_provider]

    test "renders token when data is valid", %{
      conn: conn,
      token: owner,
      workbench_provider: provider
    } do
      path = ~p"/rest/v1/workbench-providers/#{provider.id}/tokens"

      conn = post(conn, path, JSON.encode!(@create_attrs))

      assert %{"name" => "home-gpu", "token" => raw, "issued_at" => issued_at} =
               json_response(conn, 201)["data"]

      assert {:ok, issued_at, 0} = DateTime.from_iso8601(issued_at)
      assert abs(DateTime.diff(DateTime.utc_now(), issued_at)) < 60
      assert_operation_response(conn, "issue_workbench_provider_token")

      conn = post(authorize(build_conn(), owner), path, JSON.encode!(%{"name" => "attic"}))
      refute json_response(conn, 201)["data"]["token"] == raw
    end

    test "renders errors when data is invalid", %{conn: conn, workbench_provider: provider} do
      conn =
        post(
          conn,
          ~p"/rest/v1/workbench-providers/#{provider.id}/tokens",
          JSON.encode!(@invalid_attrs)
        )

      assert json_response(conn, 422)["errors"] != %{}
    end
  end

  defp create_workbench_provider(%{scope: scope}) do
    %{workbench_provider: workbench_provider_fixture(scope)}
  end

  defp create_token(%{scope: scope, workbench_provider: provider}) do
    {:ok, token} =
      WorkbenchProviders.create_workbench_provider_token(scope, provider, @create_attrs)

    %{workbench_provider_token: token}
  end
end
