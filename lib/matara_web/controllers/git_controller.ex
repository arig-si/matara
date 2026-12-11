defmodule MataraWeb.GitController do
  use MataraWeb, :controller

  alias Matara.CrossContext
  alias Matara.Repositories
  alias Matara.Runtime
  alias MataraWeb.Endpoint
  alias MataraWeb.Rest.BearerAuth
  alias MataraWeb.Rest.Errors

  plug BearerAuth, :text when action != :not_found

  def clone_url(%{work_order_id: order_id, name: name}, base_url \\ Endpoint.url()),
    do: base_url <> Endpoint.path("/work_orders/#{order_id}/git/#{name}.git")

  def refs(conn, %{"id" => id, "repo" => repo}) do
    case conn.query_string |> URI.query_decoder() |> Enum.to_list() do
      [{"service", "git-" <> service}] when service in ["upload-pack", "receive-pack"] ->
        serve(conn, id, repo, service, :advertise)

      _ ->
        not_found(conn, %{})
    end
  end

  def upload(conn, %{"id" => id, "repo" => repo}), do: serve(conn, id, repo, "upload-pack", :rpc)

  def receive_pack(conn, %{"id" => id, "repo" => repo}),
    do: serve(conn, id, repo, "receive-pack", :rpc)

  def not_found(conn, _params), do: error(conn, :not_found)

  defp serve(%{assigns: %{current_scope: scope}} = conn, id, repo, service, mode) do
    with [name, ""] when name != "" <- String.split(repo, ".git"),
         {:ok, repository} <- CrossContext.access_repository(scope, id, name, service),
         :ok <-
           if(service == "receive-pack", do: Runtime.runner_command_allowed(scope), else: :ok) do
      Repositories.serve(conn, repository, service, mode)
    else
      {:error, reason} -> error(conn, reason)
      _ -> not_found(conn, %{})
    end
  end

  defp error(conn, {:unknown_repository, id, name}),
    do: conn |> put_status(404) |> text("Work Order #{id} has no Repository #{name}")

  defp error(conn, :unauthenticated), do: BearerAuth.unauthenticated(conn, :text)

  defp error(conn, {:rule, message}), do: text(put_status(conn, :conflict), message)
  defp error(conn, {:forbidden, message}), do: text(put_status(conn, :forbidden), message)
  defp error(conn, status), do: text(put_status(conn, status), Errors.message(status))
end
