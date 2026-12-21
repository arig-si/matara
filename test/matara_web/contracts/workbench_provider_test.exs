defmodule MataraWeb.Contracts.WorkbenchProviderTest do
  use MataraWeb.ConnCase, async: true

  import Matara.AcceptanceFixtures
  import Matara.WorkbenchProvidersFixtures

  alias Matara.Access.Scope
  alias Matara.WorkbenchProviders

  @path "/workbench-provider/v1/socket"
  @owner %Scope{kind: :user, role: :owner}

  setup do
    provider = workbench_provider_fixture(@owner)

    {:ok, token} =
      WorkbenchProviders.create_workbench_provider_token(@owner, provider, %{"name" => "home"})

    %{provider: provider, token: token.token}
  end

  test "refuses a missing or unknown token", %{conn: conn} do
    assert %{"errors" => %{"detail" => "Authentication required"}} =
             conn |> get(@path) |> json_response(401)

    assert "unknown" |> authorized(conn) |> get(@path) |> json_response(401)
  end

  test "refuses the token of a user", %{conn: conn} do
    {_owner, token} = owner_fixture()

    assert token |> authorized(conn) |> get(@path) |> json_response(401)
  end

  test "refuses a token whose provider was deleted", %{conn: conn, provider: provider} = ctx do
    {:ok, _} = WorkbenchProviders.delete_workbench_provider(@owner, provider)

    assert ctx.token |> authorized(conn) |> get(@path) |> json_response(401)
  end

  test "refuses a request that is not a WebSocket upgrade", %{conn: conn, token: token} do
    assert %{"errors" => %{"detail" => "Malformed request"}} =
             token |> authorized(conn) |> get(@path) |> json_response(400)
  end

  defp authorized(token, conn), do: authorize(conn, token)
end
