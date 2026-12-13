defmodule MataraWeb.Plugs.RunnerWorkItem do
  @moduledoc false
  @behaviour Plug

  import Plug.Conn

  alias MataraWeb.Rest.Errors

  @impl true
  def init(opts), do: opts

  @impl true
  def call(%{path_params: %{"id" => id}} = conn, _opts) do
    if conn.assigns.current_scope.subject_id == id do
      conn
    else
      conn
      |> Errors.context({:forbidden, "Only the Runner of Work Item #{id} can call this route."})
      |> halt()
    end
  end
end
