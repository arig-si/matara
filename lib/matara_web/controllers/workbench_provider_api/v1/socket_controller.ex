defmodule MataraWeb.WorkbenchProviderApi.V1.SocketController do
  use MataraWeb, :controller

  alias MataraWeb.Rest.Errors
  alias MataraWeb.WorkbenchProviderApi.V1.Socket

  @max_message_bytes 8_000_000
  @max_frame_header_bytes 14
  @idle_timeout_ms Application.compile_env(:matara, :workbench_provider_idle_timeout_ms, 90_000)

  def show(conn, _params) do
    state = %Socket{
      workbench_provider: conn.assigns.workbench_provider,
      token_id: conn.assigns.token_id
    }

    WebSockAdapter.upgrade(conn, Socket, state,
      timeout: @idle_timeout_ms,
      max_frame_size: @max_message_bytes + @max_frame_header_bytes,
      compress: false
    )
  rescue
    _error in WebSockAdapter.UpgradeError -> Errors.bad_request(conn)
  end
end
