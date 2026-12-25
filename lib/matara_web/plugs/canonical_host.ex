defmodule MataraWeb.Plugs.CanonicalHost do
  @moduledoc false
  @behaviour Plug

  import Phoenix.Controller
  import Plug.Conn

  @impl true
  def init(opts), do: opts

  @impl true
  def call(%{host: "127.0.0.1", method: "GET"} = conn, _opts) do
    if MataraWeb.Endpoint.host() == "localhost",
      do: conn |> redirect(external: current_url(conn)) |> halt(),
      else: conn
  end

  def call(conn, _opts), do: conn
end
