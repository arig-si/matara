defmodule MataraWeb.Plugs.WorkbenchProviderAuth do
  @moduledoc false
  @behaviour Plug

  import Plug.Conn

  alias Matara.WorkbenchProviders
  alias MataraWeb.Plugs.BearerToken
  alias MataraWeb.Rest.Errors

  @impl true
  def init(opts), do: opts

  @impl true
  def call(conn, _opts) do
    conn = put_resp_header(conn, "cache-control", "no-store")

    with {:ok, token} <- BearerToken.fetch(conn),
         {:ok, provider, token_id} <- WorkbenchProviders.authenticate_workbench_provider(token) do
      conn
      |> assign(:workbench_provider, provider)
      |> assign(:token_id, token_id)
    else
      _ -> conn |> Errors.context(:unauthenticated) |> halt()
    end
  end
end
