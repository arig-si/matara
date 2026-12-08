defmodule MataraWeb.WorkItemMcp.Forward do
  @moduledoc false
  @behaviour Plug

  import Plug.Conn

  alias Matara.Revisions
  alias Matara.Floors
  alias Matara.Work.Evented
  alias MataraWeb.HttpRelay
  alias MataraWeb.Rest.Errors

  @methods ~w(GET POST DELETE)
  @impl true
  def init(opts), do: opts

  @impl true
  def call(conn, _opts) do
    %{"id" => item_id, "name" => name} = conn.path_params
    scope = conn.assigns.current_scope
    conn = delete_req_header(conn, "authorization")

    case Revisions.mcp_server_for_runner(scope, item_id, name) do
      {:ok, declaration} -> forward(conn, scope, item_id, name, declaration)
      {:error, reason} -> Errors.context(conn, reason)
    end
  end

  defp forward(%{method: method} = conn, _scope, _item_id, _name, _declaration)
       when method not in @methods do
    conn |> put_resp_header("allow", Enum.join(@methods, ", ")) |> send_resp(405, "")
  end

  defp forward(conn, scope, item_id, name, declaration) do
    HttpRelay.with_body(conn, item_id, fn conn, body ->
      # Recheck after subscribing so an item that ended while reading the
      # request body or declaration cannot dispatch.
      with {:ok, item} <- Evented.get_work_item(scope, item_id),
           false <- Evented.work_item_ended?(item) do
        dispatch(conn, item_id, name, declaration, body)
      else
        true -> HttpRelay.item_ended(conn)
        {:error, reason} -> Errors.context(conn, reason)
      end
    end)
  end

  defp dispatch(conn, item_id, name, declaration, body) do
    case Floors.resolve_secret_headers(declaration.floor_id, declaration.headers) do
      {:ok, headers} ->
        uri = URI.parse(declaration.url)
        target = target(uri, conn.query_string)

        if HttpRelay.valid_target?(target) do
          HttpRelay.exchange(conn, item_id, uri, target, headers, body, "MCP")
        else
          HttpRelay.setup_failed(conn, "MCP")
        end

      {:error, {:missing_secret, secret}} ->
        message =
          "MCP server #{name} requires Floor secret #{secret}, which is not set. No request was sent."

        Errors.context(conn, {:rule, message})

      {:error, :secret_unavailable} ->
        HttpRelay.setup_failed(conn, "MCP")
    end
  end

  defp target(uri, inbound_query) do
    path = uri.path || "/"

    case {uri.query, inbound_query} do
      {nil, ""} -> path
      {configured, ""} -> path <> "?" <> configured
      {configured, inbound} when configured in [nil, ""] -> path <> "?" <> inbound
      {configured, inbound} -> path <> "?" <> configured <> "&" <> inbound
    end
  end
end
