defmodule MataraWeb.Rest.V1.WorkbenchProviderControllerTest do
  use MataraWeb.ConnCase, async: true

  import Matara.AcceptanceFixtures
  import Matara.WorkbenchProvidersFixtures
  import OpenApiSpex.TestAssertions

  alias Matara.WorkbenchProviders

  @create_attrs %{"name" => "Workshop"}
  @update_attrs %{"name" => "Workshop GPU"}
  @invalid_attrs %{"name" => nil}

  setup :register_and_authorize_owner

  describe "index" do
    test "lists all workbench_providers", %{conn: conn} do
      conn = get(conn, ~p"/rest/v1/workbench-providers")
      assert json_response(conn, 200)["data"] == []
      assert_operation_response(conn, "list_workbench_providers")
    end

    test "renders forbidden for an Admin" do
      conn = authorize(build_conn(), user_token(user(:admin)).token)
      assert json_response(get(conn, ~p"/rest/v1/workbench-providers"), 403)
    end
  end

  describe "create workbench_provider" do
    test "renders workbench_provider when data is valid", %{conn: conn} do
      grants = [%{"floor_id" => floor_fixture().id}]
      attrs = Map.put(@create_attrs, "floor_grants", grants)

      conn = post(conn, ~p"/rest/v1/workbench-providers", JSON.encode!(attrs))
      assert %{"id" => id} = json_response(conn, 201)["data"]
      assert_operation_response(conn, "create_workbench_provider")

      conn = get(conn, ~p"/rest/v1/workbench-providers/#{id}")

      assert %{"id" => ^id, "name" => "Workshop", "floor_grants" => ^grants} =
               json_response(conn, 200)["data"]

      assert_operation_response(conn, "get_workbench_provider")
    end

    test "renders errors when data is invalid", %{conn: conn} do
      conn = post(conn, ~p"/rest/v1/workbench-providers", JSON.encode!(@invalid_attrs))
      assert json_response(conn, 422)["errors"] != %{}
    end
  end

  describe "update workbench_provider" do
    setup [:create_workbench_provider]

    test "renders workbench_provider when data is valid", %{
      conn: conn,
      token: token,
      workbench_provider: %{id: id}
    } do
      id = to_string(id)
      conn = patch(conn, ~p"/rest/v1/workbench-providers/#{id}", JSON.encode!(@update_attrs))
      assert %{"id" => ^id} = json_response(conn, 200)["data"]
      assert_operation_response(conn, "update_workbench_provider")

      conn = get(authorize(build_conn(), token), ~p"/rest/v1/workbench-providers/#{id}")
      assert %{"id" => ^id, "name" => "Workshop GPU"} = json_response(conn, 200)["data"]
    end

    test "renders errors when data is invalid", %{conn: conn, workbench_provider: provider} do
      conn =
        patch(conn, ~p"/rest/v1/workbench-providers/#{provider.id}", JSON.encode!(@invalid_attrs))

      assert json_response(conn, 422)["errors"] != %{}
    end
  end

  describe "delete workbench_provider" do
    setup [:create_workbench_provider]

    test "deletes chosen workbench_provider", %{conn: conn, workbench_provider: provider} do
      conn = delete(conn, ~p"/rest/v1/workbench-providers/#{provider.id}")
      assert json_response(conn, 200)["data"]["id"] == to_string(provider.id)
      assert_operation_response(conn, "delete_workbench_provider")

      assert_error_sent 404, fn ->
        get(conn, ~p"/rest/v1/workbench-providers/#{provider.id}")
      end
    end
  end

  describe "show workbench_provider" do
    test "renders whether the provider is connected", %{conn: conn, scope: scope} do
      provider = workbench_provider_fixture(scope)

      {:ok, token} =
        WorkbenchProviders.create_workbench_provider_token(scope, provider, %{"name" => "home"})

      path = ~p"/rest/v1/workbench-providers/#{provider.id}"

      assert json_response(get(conn, path), 200)["data"]["connected"] == false

      test_pid = self()

      Task.start_link(fn ->
        {:ok, _} = WorkbenchProviders.connect_workbench_provider(provider.id, token.id)
        send(test_pid, :connected)
        receive do: (:stop -> :ok)
      end)

      assert_receive :connected
      assert %{"connected" => true} = json_response(get(conn, path), 200)["data"]

      assert [%{"connected" => true}] =
               json_response(get(conn, ~p"/rest/v1/workbench-providers"), 200)["data"]

      assert_operation_response(get(conn, path), "get_workbench_provider")
    end

    test "renders a bad request for a malformed id", %{conn: conn} do
      assert_error_sent 400, fn -> get(conn, ~p"/rest/v1/workbench-providers/nonsense") end
    end
  end

  defp create_workbench_provider(%{scope: scope}) do
    %{workbench_provider: workbench_provider_fixture(scope)}
  end
end
