defmodule MataraWeb.CustomerMcp.Transport do
  @moduledoc false
  @behaviour Plug

  import Plug.Conn

  alias Matara.Accounts.Scope
  alias MataraWeb.CustomerMcp.Protocol
  alias MataraWeb.{Endpoint, Rest.BearerAuth}
  alias Plug.Conn.Utils

  @max_body 1_048_576
  @quality ~r/\A(?:0\.[0-9]{1,3}|1(?:\.0{0,3})?)\z/
  @quality_parameter ~r/;[ \t]*q(?:[ \t=;]|\z)/i
  @quoted_value ~r/"(?:[^"\\]|\\.)*"/

  @impl true
  def init(opts), do: opts

  @impl true
  def call(conn, _opts) do
    previous_level = Logger.get_process_level(self())

    # Ecto can log bound values at debug level. Keep this restriction local to
    # this request process so other endpoint paths keep their configured level.
    if previous_level == nil or Logger.compare_levels(previous_level, :info) == :lt do
      Logger.put_process_level(self(), :info)
    end

    try do
      admit(conn)
    after
      restore_log_level(previous_level)
    end
  end

  defp restore_log_level(nil), do: Logger.delete_process_level(self())
  defp restore_log_level(level), do: Logger.put_process_level(self(), level)

  defp admit(conn) do
    conn = put_resp_header(conn, "cache-control", "no-store")

    response =
      with :ok <- check_origin(get_req_header(conn, "origin")),
           :ok <- check_method(conn.method),
           %{halted: false} = conn <- authenticate(conn),
           %Scope{kind: :person} = scope <- conn.assigns.current_scope,
           :ok <- check_content_type(conn),
           :ok <- check_accept(conn),
           {:ok, body, conn} <- read_body(conn, length: @max_body + 1) do
        if byte_size(body) <= @max_body do
          reply(conn, Protocol.handle(body, conn.req_headers, scope))
        else
          send_resp(conn, 413, "")
        end
      else
        {:error, 405} -> conn |> put_resp_header("allow", "POST") |> send_resp(405, "")
        {:error, status} when is_integer(status) -> send_resp(conn, status, "")
        %{halted: true} = conn -> conn
        %Scope{} -> send_resp(conn, 403, "")
        {:more, _, conn} -> send_resp(conn, 413, "")
        {:error, _} -> send_resp(conn, 400, "")
      end

    headers =
      Enum.reject(response.req_headers, fn {key, _value} ->
        key in ["authorization", "cookie"]
      end)

    %{response | req_headers: headers, assigns: Map.delete(response.assigns, :current_scope)}
  end

  defp check_origin([]), do: :ok

  defp check_origin([origin]) do
    public_url = Endpoint.url()
    %URI{scheme: scheme, host: host, port: port} = URI.parse(public_url)
    host = if String.contains?(host, ":"), do: "[" <> host <> "]", else: host

    if origin in [public_url, "#{scheme}://#{host}:#{port}"],
      do: :ok,
      else: {:error, 403}
  end

  defp check_origin(_origins), do: {:error, 403}

  defp check_method("POST"), do: :ok
  defp check_method(_method), do: {:error, 405}

  defp authenticate(conn) do
    BearerAuth.call(conn, :text)
  rescue
    _error in [DBConnection.ConnectionError, Postgrex.Error] -> {:error, 500}
  end

  defp check_content_type(conn) do
    with [value] <- conn |> get_req_header("content-type") |> Enum.uniq(),
         {:ok, "application", "json", _params} <- Utils.media_type(value) do
      :ok
    else
      _ -> {:error, 415}
    end
  end

  defp check_accept(conn) do
    offers =
      for header <- get_req_header(conn, "accept"),
          offer <- accept_offers(header),
          {:ok, type, subtype, params} <- [Utils.media_type(offer)],
          positive_quality?(offer, params),
          into: MapSet.new(),
          do: {type, subtype}

    if MapSet.member?(offers, {"application", "json"}) and
         MapSet.member?(offers, {"text", "event-stream"}),
       do: :ok,
       else: {:error, 406}
  end

  defp accept_offers(header) do
    # Quoted media parameters may contain a comma or semicolon.
    unquoted = Regex.replace(@quoted_value, header, "quoted-value")
    if String.contains?(unquoted, ~s(")), do: [], else: Utils.list(unquoted)
  end

  defp positive_quality?(offer, %{"q" => quality}) do
    Regex.match?(@quality, quality) and quality not in ~w(0.0 0.00 0.000) and
      length(Regex.scan(@quality_parameter, offer)) == 1
  end

  defp positive_quality?(offer, _params), do: not Regex.match?(@quality_parameter, offer)

  defp reply(conn, {401, nil}), do: BearerAuth.unauthenticated(conn, :text)

  defp reply(conn, {status, nil}), do: send_resp(conn, status, "")

  defp reply(conn, {status, body}) do
    conn |> put_resp_content_type("application/json") |> send_resp(status, JSON.encode!(body))
  end

  defp reply(conn, {429, body, retry_after}) do
    conn |> put_resp_header("retry-after", Integer.to_string(retry_after)) |> reply({429, body})
  end
end
