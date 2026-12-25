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

  def forward(%{method: "GET"} = conn, _params) do
    path = path(conn)

    if HttpRelay.dot_segment?(path) do
      answer(conn, 404, "Not found.")
    else
      %{path_params: %{"identifier" => identifier}, assigns: %{current_scope: scope}} = conn
      url = target(conn, path)
      pass_back(conn, ExtensionRequest.send(scope, identifier, url, conn.req_headers))
    end
  end

  def forward(conn, _params) do
    conn |> put_resp_header("allow", "GET, HEAD") |> answer(405, "The method is not allowed.")
  end

  defp require_sign_in(conn, _opts) do
    if Extensions.public_route?(conn.path_params["identifier"], "/" <> path(conn)),
      do: conn,
      else: require_authenticated_user(conn, [])
  end

  defp path(%{path_params: %{"rest" => rest}} = conn) do
    path = Enum.map_join(rest, "/", &URI.encode(&1, fn char -> URI.char_unreserved?(char) end))
    if path != "" and String.ends_with?(conn.request_path, "/"), do: path <> "/", else: path
  end

  defp target(conn, path) do
    query = URI.encode(conn.query_string, &(URI.char_unescaped?(&1) or &1 == ?%))
    "./" <> path <> if(query == "", do: "", else: "?" <> query)
  end

  defp pass_back(conn, {:ok, response}) do
    headers =
      for {name, values} <- response.headers, name != "set-cookie" do
        {name, Enum.join(values, ", ")}
      end

    conn
    |> merge_resp_headers(HttpRelay.end_to_end_headers(headers))
    |> send_resp(response.status, response.body)
  end

  defp pass_back(conn, {:error, reason}) do
    {status, text} = Map.fetch!(@errors, reason)
    answer(conn, status, text)
  end

  defp answer(conn, status, text),
    do: conn |> put_resp_content_type("text/plain") |> send_resp(status, text)
end
