defmodule MataraWeb.ExtensionProxyController do
  use MataraWeb, :controller

  import MataraWeb.UserAuth, only: [require_authenticated_user: 2]

  alias Matara.Extensions
  alias MataraWeb.ExtensionRequest
  alias MataraWeb.HttpRelay

  @errors %{
    not_found: {404, "No such Extension."},
    not_connected: {502, "The Extension is not connected."},
    bad_gateway: {502, "The request to the Extension failed."},
    timeout: {504, "The Extension did not answer in time."}
  }

  plug :require_sign_in
  plug :refuse_forged_post

  def forward(%{method: method} = conn, _params) when method in ["GET", "POST"] do
    path = path(conn)

    if HttpRelay.dot_segment?(path) do
      answer(conn, 404, "Not found.")
    else
      %{path_params: %{"identifier" => identifier}, assigns: %{current_scope: scope}} = conn

      case ExtensionRequest.relay(conn, scope, identifier, target(conn, path)) do
        {:ok, conn} ->
          conn

        {:error, reason, conn} ->
          {status, text} = Map.fetch!(@errors, reason)
          answer(conn, status, text)
      end
    end
  end

  def forward(conn, _params) do
    conn
    |> put_resp_header("allow", "GET, HEAD, POST")
    |> answer(405, "The method is not allowed.")
  end

  defp require_sign_in(conn, _opts) do
    if Extensions.public_route?(conn.path_params["identifier"], "/" <> path(conn)),
      do: conn,
      else: require_authenticated_user(conn, [])
  end

  defp refuse_forged_post(%{method: "POST", assigns: %{current_scope: %{}}} = conn, _opts) do
    if own_origin?(conn),
      do: conn,
      else: conn |> answer(403, "The request does not come from a page of this Matara.") |> halt()
  end

  defp refuse_forged_post(conn, _opts), do: conn

  defp own_origin?(conn) do
    host = conn |> get_req_header("host") |> List.first(conn.host)

    case get_req_header(conn, "origin") do
      [origin] ->
        origin in [MataraWeb.Endpoint.url(), "http://#{host}", "https://#{host}"]

      _missing ->
        false
    end
  end

  defp path(%{path_params: %{"rest" => rest}} = conn) do
    path = Enum.map_join(rest, "/", &URI.encode(&1, fn char -> URI.char_unreserved?(char) end))
    if path != "" and String.ends_with?(conn.request_path, "/"), do: path <> "/", else: path
  end

  defp target(conn, path) do
    query = URI.encode(conn.query_string, &(URI.char_unescaped?(&1) or &1 == ?%))
    "./" <> path <> if(query == "", do: "", else: "?" <> query)
  end

  defp answer(conn, status, text),
    do: conn |> put_resp_content_type("text/plain") |> send_resp(status, text)
end
