defmodule MataraWeb.Mcp.Forward do
  @moduledoc false
  @behaviour Plug

  import Plug.Conn

  alias Matara.Floors
  alias Matara.Floors.Secrets
  alias Matara.Work.{Access, Item}
  alias MataraWeb.Mcp.Upstream
  alias MataraWeb.Rest.Errors

  @methods ~w(GET POST DELETE)
  @hop_headers ~w(connection keep-alive proxy-authenticate proxy-authorization proxy-connection
                  te trailer transfer-encoding upgrade)

  @impl true
  def init(opts), do: opts

  @impl true
  def call(conn, _opts) do
    %{"id" => item_id, "name" => name} = conn.path_params
    scope = conn.assigns.current_scope
    conn = delete_req_header(conn, "authorization")

    case Floors.mcp_server_for_runner(scope, item_id, name) do
      {:ok, declaration} -> forward(conn, scope, item_id, name, declaration)
      {:error, reason} -> Errors.context(conn, reason)
    end
  end

  defp forward(%{method: method} = conn, _scope, _item_id, _name, _declaration)
       when method not in @methods do
    conn |> put_resp_header("allow", Enum.join(@methods, ", ")) |> send_resp(405, "")
  end

  defp forward(conn, scope, item_id, name, declaration) do
    case read_raw_body(conn) do
      {:ok, body, conn} ->
        :ok = Item.subscribe_ended(item_id)

        try do
          # Subscribe first, then read the committed state to cover an item
          # that ended while the request body or declaration was being read.
          with {:ok, item} <- Access.item(scope, item_id),
               false <- Item.final?(item) do
            dispatch(conn, item_id, name, declaration, body)
          else
            true -> finish({{:item_ended, :before_dispatch}, conn})
            {:error, reason} -> Errors.context(conn, reason)
          end
        after
          Item.unsubscribe_ended(item_id)
        end

      {:more, _body, conn} ->
        Errors.request_too_large(conn)

      {:error, _reason} ->
        Errors.bad_request(conn)
    end
  end

  defp read_raw_body(conn) do
    read_body(conn, length: 8_000_000)
  rescue
    _error in [Bandit.HTTPError, Bandit.TransportError] -> {:error, :body_unreadable}
  end

  defp dispatch(conn, item_id, name, declaration, body) do
    case Secrets.resolve_headers(declaration.floor_id, declaration.headers) do
      {:ok, declared} ->
        headers = request_headers(conn, declared)

        conn
        |> Upstream.exchange(item_id, declaration.url, headers, body, &respond/3)
        |> finish()

      {:error, {:missing_secret, secret}} ->
        message =
          "MCP server #{name} requires Floor secret #{secret}, which is not set. No request was sent."

        Errors.context(conn, {:rule, message})

      {:error, :secret_unavailable} ->
        finish({:before_dispatch, conn})
    end
  end

  defp request_headers(conn, declared) do
    replace = MapSet.new(declared, &elem(&1, 0))

    conn.req_headers
    |> end_to_end_headers()
    |> Enum.reject(fn {name, _} ->
      name in ~w(host content-length expect) or MapSet.member?(replace, name)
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

    if status in [204, 205, 304] or {"content-length", "0"} in headers do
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

    nominated =
      for {"connection", value} <- headers,
          name <- :binary.split(value, ",", [:global]) do
        name |> String.trim() |> String.downcase(:ascii)
      end

    Enum.reject(headers, fn {name, _value} -> name in @hop_headers or name in nominated end)
  end

  defp finish({:ok, conn}), do: conn
  defp finish({:downstream_closed, conn}), do: drop_response(conn)

  defp finish({:before_dispatch, conn}),
    do: bad_gateway(conn, "MCP upstream setup failed. No request was sent.")

  defp finish({:after_dispatch, %{state: :unset} = conn}),
    do:
      bad_gateway(
        conn,
        "The MCP upstream connection broke after dispatch. The call may have run."
      )

  defp finish({{:item_ended, phase}, %{state: :unset} = conn}) do
    message =
      case phase do
        :before_dispatch -> "The Work Item ended. No request was sent."
        :after_dispatch -> "The Work Item ended after dispatch. The call may have run."
      end

    Errors.context(conn, {:rule, message})
  end

  defp finish({_incomplete, conn}), do: abort_response(conn)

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
