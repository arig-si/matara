defmodule MataraWeb.Plugs.BearerToken do
  @moduledoc false

  import Plug.Conn

  def fetch(conn) do
    with [authorization] <- get_req_header(conn, "authorization"),
         [scheme, token] <- String.split(authorization, " ", trim: true),
         "bearer" <- String.downcase(scheme, :ascii) do
      {:ok, token}
    else
      _ -> :error
    end
  end
end
