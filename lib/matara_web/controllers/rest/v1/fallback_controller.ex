defmodule MataraWeb.Rest.V1.FallbackController do
  @moduledoc false

  alias MataraWeb.Rest.Errors

  def init(error), do: error
  def call(conn, {:error, reason}), do: Errors.context(conn, reason)
end
