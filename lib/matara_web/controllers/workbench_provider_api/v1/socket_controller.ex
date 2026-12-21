defmodule MataraWeb.WorkbenchProviderApi.V1.SocketController do
  use MataraWeb, :controller

  alias MataraWeb.Rest.Errors
  alias MataraWeb.WorkbenchProviderApi.V1.Socket

  @idle_timeout_ms Application.compile_env(:matara, :workbench_provider_idle_timeout_ms, 90_000)

  def show(conn, _params) do
    state = %Socket{
      workbench_provider_id: conn.assigns.workbench_provider_id,
      token_id: conn.assigns.token_id
    }

    WebSockAdapter.upgrade(conn, Socket, state, timeout: @idle_timeout_ms)
  rescue
    _error in WebSockAdapter.UpgradeError -> Errors.bad_request(conn)
  end
end
