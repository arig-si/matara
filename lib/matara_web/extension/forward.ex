defmodule MataraWeb.Extension.Forward do
  @moduledoc false
  @behaviour Plug

  import Plug.Conn

  alias Matara.Extensions.Extension
  alias Matara.Runtime
  alias MataraWeb.HttpRelay
  alias MataraWeb.Rest.Errors

  @impl true
  def init(opts), do: opts

  @impl true
  def call(conn, _opts) do
    %{"identifier" => identifier} = conn.path_params
    item_id = conn.assigns.current_scope.subject_id
    conn = delete_req_header(conn, "authorization")

    cond do
      not Extension.identifier?(identifier) ->
        Errors.context(conn, :not_found)

      conn.method == "CONNECT" or get_req_header(conn, "upgrade") != [] or
          "upgrade" in HttpRelay.connection_options(conn.req_headers) ->
        conn
        |> put_status(405)
        |> Phoenix.Controller.json(%{
          errors: %{detail: "HTTP tunnels and upgrades are unsupported. No request was sent."}
        })

      true ->
        HttpRelay.with_body(conn, item_id, fn conn, body ->
          dispatch(conn, item_id, identifier, body)
        end)
    end
  end

  defp dispatch(conn, item_id, identifier, body) do
    with {:ok, extension} <-
           Runtime.extension_for_runner(conn.assigns.current_scope, item_id, identifier),
         uri = URI.parse(extension.address),
         {:ok, target} <- target(conn, uri),
         {:ok, headers} <- trusted_headers(extension) do
      HttpRelay.exchange(conn, item_id, uri, target, headers, body, "Extension")
    else
      {:error, :invalid_target} -> Errors.bad_request(conn)
      {:error, :item_ended} -> HttpRelay.item_ended(conn)
      {:error, :extension_unavailable} -> HttpRelay.setup_failed(conn, "Extension")
      {:error, reason} -> refused(conn, identifier, reason)
    end
  end

  defp target(conn, uri) do
    # Skip the four nonempty router segments in the original path. Everything
    # after the identifier, including the first slash, is the literal suffix.
    with [suffix] <-
           Regex.run(~r{\A/+[^/]+/+[^/]+/+[^/]+/+[^/]+(.*)\z}s, conn.request_path,
             capture: :all_but_first
           ),
         path = join_path(uri.path || "", suffix),
         target = if(conn.query_string == "", do: path, else: path <> "?" <> conn.query_string),
         true <- HttpRelay.valid_target?(target) do
      {:ok, target}
    else
      _ -> {:error, :invalid_target}
    end
  end

  defp join_path("", ""), do: "/"
  defp join_path(base, ""), do: base
  defp join_path(base, suffix), do: String.replace_suffix(base, "/", "") <> suffix

  defp trusted_headers(%{key: key, context: context, station_data: data}) do
    {:ok,
     [
       {"x-matara-extension-key", key},
       {"x-matara-context", encode_header(context)},
       {"x-matara-station-data", encode_header(data)}
     ]}
  rescue
    _error in [ArgumentError, Protocol.UndefinedError] -> {:error, :extension_unavailable}
  end

  defp encode_header(data), do: data |> JSON.encode!() |> Base.url_encode64(padding: false)

  defp refused(conn, identifier, :undeclared_extension) do
    detail = "This Station does not declare Extension #{identifier}. No request was sent."
    conn |> put_status(404) |> Phoenix.Controller.json(%{errors: %{detail: detail}})
  end

  defp refused(conn, identifier, :unregistered_extension) do
    Errors.context(
      conn,
      {:rule, "Extension #{identifier} is not registered. No request was sent."}
    )
  end

  defp refused(conn, _identifier, reason), do: Errors.context(conn, reason)
end
