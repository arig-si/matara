defmodule MataraWeb.HttpRelay do
  @moduledoc false

  import Plug.Conn

  alias Matara.Work.Evented
  alias MataraWeb.HttpRelay.Upstream
  alias MataraWeb.Rest.Errors

  @body_limit 8_000_000
  @hop_headers ~w(connection keep-alive proxy-authenticate proxy-authorization proxy-connection
                  te trailer transfer-encoding upgrade)

  def with_body(conn, item_id, dispatch) do
    case read_raw_body(conn) do
      {:ok, body, conn} when byte_size(body) <= @body_limit ->
        :ok = Evented.subscribe_work_item_ended(item_id)

        try do
          dispatch.(conn, body)
        after
          Evented.unsubscribe_work_item_ended(item_id)
        end

      {result, _body, conn} when result in [:ok, :more] ->
        Errors.request_too_large(conn)

      {:error, _reason} ->
        Errors.bad_request(conn)
    end
  end

  defp read_raw_body(conn) do
    # Reading one extra byte accepts a chunked body exactly at the limit.
    read_body(conn, length: @body_limit + 1)
  rescue
    _error in [Bandit.HTTPError, Bandit.TransportError] -> {:error, :body_unreadable}
  end

  def exchange(conn, item_id, uri, target, headers, body, upstream_name) do
    if dot_segment?(target) do
      conn
      |> put_status(400)
      |> Phoenix.Controller.json(%{
        errors: %{
          detail: "Dot segments are not allowed in the forwarding path. No request was sent."
        }
      })
    else
      conn
      |> Upstream.exchange(item_id, uri, target, request_headers(conn, headers), body, &respond/3)
      |> finish(upstream_name)
    end
  end

  defp dot_segment?(target) do
    [path | _query] = :binary.split(target, "?")

    # Inspect the path without rewriting it. Decode dots and separators even
    # when unrelated percent escapes elsewhere in the path are malformed.
    path = Regex.replace(~r/%2e/i, path, ".")
    path = Regex.replace(~r/%2f|%5c|\\/i, path, "/")
    Enum.any?(:binary.split(path, "/", [:global]), &(&1 in [".", ".."]))
  end

  # A raw query can contain a literal percent. Check request-line boundaries
  # ourselves so Mint does not require the target to be percent-encoded.
  def valid_target?(<<"/", _::binary>> = target) do
    not Enum.any?(:binary.bin_to_list(target), &(&1 <= 32 or &1 in [?#, 127]))
  end

  def valid_target?(_target), do: false

  defp request_headers(conn, declared) do
    replace = MapSet.new(declared, &elem(&1, 0))

    conn.req_headers
    |> end_to_end_headers()
    |> Enum.reject(fn {name, _} ->
      name in ~w(authorization host content-length expect) or MapSet.member?(replace, name)
    end)
    |> Kernel.++(declared)
  end

  defp respond(conn, status, headers) do
    headers = end_to_end_headers(headers)
    names = MapSet.new(headers, &elem(&1, 0))

    conn =
      conn
      |> disable_compression()
      |> Map.update!(:resp_headers, &Enum.reject(&1, fn {name, _} -> name in names end))
      |> prepend_resp_headers(headers)

    if conn.method == "HEAD" or status in [204, 205, 304] or {"content-length", "0"} in headers do
      send_resp(conn, status, "")
    else
      send_chunked(conn, status)
    end
  end

  # Bandit negotiates compression before the Plug runs. Disable it for this
  # response so headers and bytes retain the upstream representation.
  defp disable_compression(%{adapter: {Bandit.Adapter, adapter}} = conn) do
    adapter = update_in(adapter.opts.http, &Keyword.put(&1, :compress, false))
    %{conn | adapter: {Bandit.Adapter, %{adapter | content_encodings: []}}}
  end

  defp disable_compression(conn), do: conn

  defp end_to_end_headers(headers) do
    headers = Enum.map(headers, fn {name, value} -> {String.downcase(name, :ascii), value} end)

    nominated = connection_options(headers)
    Enum.reject(headers, fn {name, _value} -> name in @hop_headers or name in nominated end)
  end

  def connection_options(headers) do
    for {"connection", value} <- headers,
        name <- :binary.split(value, ",", [:global]) do
      name |> String.trim() |> String.downcase(:ascii)
    end
  end

  defp finish({:ok, conn}, _upstream_name), do: conn
  defp finish({:downstream_closed, conn}, _upstream_name), do: drop_response(conn)
  defp finish({:before_dispatch, conn}, upstream_name), do: setup_failed(conn, upstream_name)

  defp finish({:after_dispatch, %{state: :unset} = conn}, upstream_name) do
    bad_gateway(
      conn,
      "The #{upstream_name} upstream connection broke after dispatch. The call may have run."
    )
  end

  defp finish({{:item_ended, phase}, %{state: :unset} = conn}, _upstream_name),
    do: item_ended(conn, phase)

  defp finish({_incomplete, conn}, _upstream_name), do: abort_response(conn)

  def setup_failed(conn, upstream_name),
    do: bad_gateway(conn, "#{upstream_name} upstream setup failed. No request was sent.")

  def item_ended(conn, phase \\ :before_dispatch) do
    message =
      case phase do
        :before_dispatch -> "The Work Item ended. No request was sent."
        :after_dispatch -> "The Work Item ended after dispatch. The call may have run."
      end

    Errors.context(conn, {:rule, message})
  end

  # Returning a chunked Bandit response normally emits a successful terminator.
  # Close HTTP/1 or reset just the HTTP/2 stream when the body is incomplete.
  defp abort_response(
         %{adapter: {Bandit.Adapter, %{transport: %Bandit.HTTP2.Stream{} = stream} = adapter}} =
           conn
       ) do
    error = %Bandit.HTTP2.Errors.StreamError{error_code: Bandit.HTTP2.Errors.internal_error()}
    stream = Bandit.HTTPTransport.send_on_error(stream, error)
    %{conn | state: :sent, adapter: {Bandit.Adapter, %{adapter | transport: stream}}}
  end

  defp abort_response(conn), do: drop_response(conn)

  defp drop_response(
         %{adapter: {Bandit.Adapter, %{transport: %Bandit.HTTP1.Socket{} = socket} = adapter}} =
           conn
       ) do
    socket = %{socket | close_after_response: true, keepalive: false}
    %{conn | state: :sent, adapter: {Bandit.Adapter, %{adapter | transport: socket}}}
  end

  defp drop_response(
         %{adapter: {Bandit.Adapter, %{transport: %Bandit.HTTP2.Stream{} = stream} = adapter}} =
           conn
       ) do
    %{
      conn
      | state: :sent,
        adapter: {Bandit.Adapter, %{adapter | transport: %{stream | state: :closed}}}
    }
  end

  defp drop_response(conn), do: conn

  defp bad_gateway(conn, detail) do
    conn
    |> put_status(502)
    |> Phoenix.Controller.json(%{errors: %{detail: detail}})
  end
end
