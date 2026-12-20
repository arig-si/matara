defmodule MataraWeb.Rest.V1.WorkbenchProviderTokenControllerTest do
  use MataraWeb.ConnCase, async: true

  import Matara.WorkbenchProvidersFixtures

  @invalid_attrs %{"name" => ""}

  setup :register_and_authorize_owner

  describe "create token" do
    setup [:create_workbench_provider]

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
end
