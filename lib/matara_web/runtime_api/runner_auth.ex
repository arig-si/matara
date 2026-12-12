defmodule MataraWeb.RuntimeApi.RunnerAuth do
  @moduledoc false
  @behaviour Plug

  import Plug.Conn

  alias Matara.Access.Scope
  alias Matara.CrossContext
  alias Matara.Work
  alias MataraWeb.Rest.BearerAuth
  alias MataraWeb.Rest.Errors

  @refused "Only the Runner of a Work Item can call /runtime/v1/runner."

  @impl true
  def init(opts), do: opts

  @impl true
  def call(conn, _opts) do
    conn = put_resp_header(conn, "cache-control", "no-store")

    with {:ok, token} <- BearerAuth.bearer_token(conn),
         {:ok, %Scope{kind: :runner, subject_id: id}} <- CrossContext.authenticate_token(token),
         {:ok, item} <- Work.find_work_item(id) do
      assign(conn, :work_item, item)
    else
      {:ok, %Scope{}} -> refuse(conn)
      {:error, :forbidden} -> refuse(conn)
      _ -> conn |> Errors.context(:unauthenticated) |> halt()
    end
  end

  defp refuse(conn), do: conn |> Errors.context({:forbidden, @refused}) |> halt()
end
