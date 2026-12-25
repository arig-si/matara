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

  plug :fetch_route
  plug :require_sign_in

  def forward(%{assigns: %{route: route, current_scope: scope}} = conn, _params) do
    path = path(conn)
    identifier = conn.path_params["identifier"]

    cond do
      conn.method not in route.methods ->
        conn
        |> put_resp_header("allow", Enum.join(route.methods, ", "))
        |> answer(405, "The method is not allowed.")

      HttpRelay.dot_segment?(path) ->
        answer(conn, 404, "Not found.")

      conn.method == "GET" ->
        url = target(conn, path)
        pass_back(conn, ExtensionRequest.send(scope, identifier, url, conn.req_headers))

      true ->
        case ExtensionRequest.relay(conn, scope, identifier, target(conn, path)) do
          {:ok, conn} -> conn
          {:error, conn, reason} -> pass_back(conn, {:error, reason})
        end
    end
  end

  defp fetch_route(conn, _opts),
    do: assign(conn, :route, Extensions.route(conn.path_params["identifier"], "/" <> path(conn)))

  defp require_sign_in(%{assigns: %{route: %{public: true}}} = conn, _opts), do: conn
  defp require_sign_in(conn, _opts), do: require_authenticated_user(conn, [])

  defp path(%{path_params: %{"rest" => rest}} = conn) do
    path = Enum.map_join(rest, "/", &URI.encode(&1, fn char -> URI.char_unreserved?(char) end))
    if path != "" and String.ends_with?(conn.request_path, "/"), do: path <> "/", else: path
  end

  defp target(conn, path) do
    query = URI.encode(conn.query_string, &(URI.char_unescaped?(&1) or &1 == ?%))
    "./" <> path <> if(query == "", do: "", else: "?" <> query)
  end

  defp pass_back(conn, {:ok, response}) do
    conn
    |> merge_resp_headers(ExtensionRequest.answer_headers(response))
    |> send_resp(response.status, response.body)
  end

  defp pass_back(conn, {:error, reason}) do
    {status, text} = Map.fetch!(@errors, reason)
    answer(conn, status, text)
  end

  defp answer(conn, status, text),
    do: conn |> put_resp_content_type("text/plain") |> send_resp(status, text)
end
