defmodule Matara.Extensions.Connection do
  @moduledoc "The WebSocket Matara opens to one Extension, and the JSON-RPC spoken on it."
  use GenServer, restart: :temporary

  alias JSONRPC.Error
  alias JSONRPC.Notification
  alias JSONRPC.Request
  alias JSONRPC.Result
  alias Matara.Extensions.Protocol
  alias Matara.Extensions.Redacted
  alias Mint.WebSocket

  require Logger

  @max_message_bytes 8_000_000
  @frame_overhead_bytes 65_536

  @timings [
    connect: 10_000,
    initialize: 5_000,
    first_retry: 500,
    max_retry: 30_000,
    stable: 30_000,
    ping: 30_000,
    silence: 90_000
  ]

  @normal 1000
  @protocol_error 1002
  @unsupported_data 1003
  @invalid_payload 1007
  @too_large 1009
  @initialize_timeout 4000
  @unsupported_protocol_version 4001

  def start_link(options), do: GenServer.start_link(__MODULE__, options, name: options[:name])

  def close(connection), do: send(connection, :close)

  def request(connection, method, params, timeout),
    do: call(connection, {:request, method, params, timeout})

  def notify(connection, method, params),
    do: GenServer.cast(connection, {:notify, method, params})

  defp call(connection, message) do
    GenServer.call(connection, message, :infinity)
  catch
    :exit, _reason -> {:error, :not_connected}
  end

  @impl true
  def init(options) do
    state = %{
      identifier: options[:identifier],
      url: options[:websocket_url],
      key: options[:key],
      connection_manager: options[:connection_manager],
      registry: options[:registry],
      registry_key: options[:registry_key],
      tasks: options[:tasks],
      handlers: options[:handlers],
      timings: Map.new(Keyword.merge(@timings, options[:timings])),
      retries: max(options[:crashes] - 1, 0),
      next_id: 1,
      pending: %{}
    }

    if options[:crashes] > 0,
      do: {:ok, state |> disconnected() |> retry_later()},
      else: {:ok, disconnected(state), {:continue, :connect}}
  end

  # A socket message holds frames as they arrived. Everything else that may hold
  # stored contents is Redacted, or is guarded where it cannot be.
  @impl true
  def format_status(status) do
    Map.new(status, fn
      {:message, {transport, _socket, _data}} when transport in [:tcp, :ssl] ->
        {:message, :redacted}

      {:log, _log} ->
        {:log, []}

      other ->
        other
    end)
  end

  @impl true
  def handle_continue(:connect, state), do: {:noreply, connect(state)}

  @impl true
  def handle_call({:request, method, params, timeout}, from, %{stage: :up} = state) do
    id = state.next_id
    text = JSONRPC.encode(%Request{id: id, method: method, params: params})

    if too_large?(text) do
      {:reply, {:error, :too_large}, state}
    else
      timer = Process.send_after(self(), {:request_timeout, id}, timeout)
      pending = Map.put(state.pending, id, {from, timer})
      {:noreply, push(%{state | next_id: id + 1, pending: pending}, {:text, text})}
    end
  end

  def handle_call(_message, _from, state), do: {:reply, {:error, :not_connected}, state}

  @impl true
  def handle_cast({:notify, method, params}, %{stage: :up} = state) do
    text = JSONRPC.encode(%Notification{method: method, params: params})

    if too_large?(text) do
      Logger.warning("Did not send #{method} to Extension #{state.identifier}: too large")
      {:noreply, state}
    else
      {:noreply, push(state, {:text, text})}
    end
  end

  def handle_cast({:notify, _method, _params}, state), do: {:noreply, state}

  @impl true
  def handle_info(:connect, state), do: {:noreply, connect(state)}

  def handle_info(:close, state) do
    Registry.unregister(state.registry, state.registry_key)
    disconnect(state, @normal)
    {:stop, :normal, state}
  end

  def handle_info({:connect_timeout, ref}, %{ref: ref, stage: :upgrading} = state),
    do: {:noreply, lost(state, :connect_timeout)}

  def handle_info({:initialize_timeout, ref}, %{ref: ref, stage: :initializing} = state),
    do: {:noreply, lost(state, :initialize_timeout, @initialize_timeout)}

  def handle_info({:ping, ref}, %{ref: ref} = state) do
    if now() - state.received_at > state.timings.silence do
      {:noreply, lost(state, :silent, @protocol_error)}
    else
      Process.send_after(self(), {:ping, ref}, state.timings.ping)
      {:noreply, push(state, :ping)}
    end
  end

  def handle_info({:stable, ref}, %{ref: ref, stage: :up} = state) do
    tell_connection_manager(state, {:extension_stable, state.identifier})
    {:noreply, %{state | retries: 0}}
  end

  def handle_info({ref, answer}, state) when is_map_key(state.handling, ref) do
    Process.demonitor(ref, [:flush])
    {id, handling} = Map.pop(state.handling, ref)
    {:noreply, answer(%{state | handling: handling}, id, answer)}
  end

  def handle_info({:DOWN, ref, :process, _pid, _reason}, state)
      when is_map_key(state.handling, ref) do
    {id, handling} = Map.pop(state.handling, ref)
    {:noreply, reply(%{state | handling: handling}, Error.new(id, :internal_error))}
  end

  def handle_info({:request_timeout, id}, state) do
    {entry, pending} = Map.pop(state.pending, id)
    with {from, _timer} <- entry, do: GenServer.reply(from, {:error, :timeout})
    {:noreply, %{state | pending: pending}}
  end

  def handle_info(_message, %{conn: nil} = state), do: {:noreply, state}

  def handle_info(message, state) do
    case read_socket(state.conn, message) do
      {:ok, conn, responses} ->
        {:noreply, received(%{state | conn: conn}, responses)}

      {:error, conn, reason, responses} ->
        state = received(%{state | conn: conn}, responses)
        {:noreply, if(state.conn, do: lost(state, reason), else: state)}

      :unknown ->
        {:noreply, state}
    end
  end

  # For the steps that hold bytes bare: an error or a stacktrace from one of them
  # may quote them, so only the exception's name and the calls are kept.
  defp guarded(step) do
    step.()
  catch
    kind, reason ->
      exception = Exception.normalize(kind, reason, __STACKTRACE__)
      exit({tag(exception), Enum.map(__STACKTRACE__, &without_arguments/1)})
  end

  defp without_arguments({module, function, arguments, location}) when is_list(arguments),
    do: {module, function, length(arguments), location}

  defp without_arguments(entry), do: entry

  defp tag(%type{}), do: type
  defp tag(reason) when is_atom(reason) or is_integer(reason), do: reason
  defp tag(reason) when is_tuple(reason) and tuple_size(reason) > 0, do: tag(elem(reason, 0))
  defp tag(_reason), do: :unknown

  defp read_socket(conn, message) do
    guarded(fn ->
      case WebSocket.stream(Redacted.reveal(conn), message) do
        {:ok, conn, responses} ->
          {:ok, Redacted.wrap(conn), Enum.map(responses, &redact_response/1)}

        {:error, conn, reason, responses} ->
          {:error, Redacted.wrap(conn), reason, Enum.map(responses, &redact_response/1)}

        :unknown ->
          :unknown
      end
    end)
  end

  defp redact_response({:data, ref, data}), do: {:data, ref, Redacted.wrap(data)}
  defp redact_response(response), do: response

  defp decode_frames(websocket, data) do
    guarded(fn ->
      case WebSocket.decode(Redacted.reveal(websocket), Redacted.reveal(data)) do
        {:ok, websocket, frames} ->
          {:ok, Redacted.wrap(websocket), Enum.map(frames, &redact_frame/1)}

        {:error, websocket, reason} ->
          {:error, Redacted.wrap(websocket), tag(reason)}
      end
    end)
  end

  defp redact_frame({kind, data}) when kind in [:text, :binary], do: {kind, Redacted.wrap(data)}
  defp redact_frame({:error, reason}), do: {:error, tag(reason)}
  defp redact_frame(frame), do: frame

  defp parse(text) do
    guarded(fn ->
      with {:ok, decoded} <- JSONRPC.decode(Redacted.reveal(text)),
           {:ok, message} <- JSONRPC.parse(decoded) do
        {:ok, redact_message(message)}
      end
    end)
  end

  defp redact_message(%type{method: "storage/" <> _} = message)
       when type in [Request, Notification],
       do: %{message | params: Redacted.wrap(message.params)}

  defp redact_message(message), do: message

  defp disconnected(state) do
    Map.merge(state, %{
      conn: nil,
      ref: nil,
      websocket: nil,
      stage: :idle,
      status: nil,
      headers: [],
      initialize_id: nil,
      handling: %{},
      received_at: nil,
      partial_bytes: 0
    })
  end

  defp connect(state) do
    with {:ok, http, ws, uri} <- endpoint(state.url),
         {:ok, conn} <-
           Mint.HTTP.connect(http, uri.host, uri.port || default_port(http),
             protocols: [:http1],
             transport_opts: [timeout: state.timings.connect]
           ),
         {:ok, conn, ref} <- upgrade(ws, conn, path(uri), state.key) do
      Process.send_after(self(), {:connect_timeout, ref}, state.timings.connect)
      %{state | conn: Redacted.wrap(conn), ref: ref, stage: :upgrading}
    else
      {:error, reason} -> lost(state, reason)
    end
  end

  defp upgrade(scheme, conn, path, key) do
    case WebSocket.upgrade(scheme, conn, path, [{"authorization", "Bearer " <> key.()}]) do
      {:ok, conn, ref} ->
        {:ok, conn, ref}

      {:error, conn, reason} ->
        Mint.HTTP.close(conn)
        {:error, reason}
    end
  rescue
    error ->
      Mint.HTTP.close(conn)
      {:error, error.__struct__}
  end

  defp endpoint(url) do
    case URI.new(url) do
      {:ok, %URI{scheme: "ws", host: host} = uri} when host not in [nil, ""] ->
        {:ok, :http, :ws, uri}

      {:ok, %URI{scheme: "wss", host: host} = uri} when host not in [nil, ""] ->
        {:ok, :https, :wss, uri}

      _other ->
        {:error, :invalid_url}
    end
  end

  defp default_port(:http), do: 80
  defp default_port(:https), do: 443

  defp path(%URI{path: path, query: query}) do
    path = if path in [nil, ""], do: "/", else: path
    if query, do: path <> "?" <> query, else: path
  end

  defp received(state, []), do: state

  defp received(%{ref: ref} = state, [{:status, ref, status} | responses]),
    do: received(%{state | status: status}, responses)

  defp received(%{ref: ref} = state, [{:headers, ref, headers} | responses]),
    do: received(%{state | headers: state.headers ++ headers}, responses)

  defp received(%{ref: ref, stage: :upgrading} = state, [{:done, ref} | responses]) do
    case WebSocket.new(Redacted.reveal(state.conn), ref, state.status, state.headers) do
      {:ok, conn, websocket} ->
        state = %{state | conn: Redacted.wrap(conn), websocket: Redacted.wrap(websocket)}
        received(initialize(state), responses)

      {:error, conn, reason} ->
        lost(%{state | conn: Redacted.wrap(conn)}, reason)
    end
  end

  defp received(%{ref: ref, websocket: websocket} = state, [{:data, ref, data} | responses])
       when not is_nil(websocket) do
    state = %{state | received_at: now()}

    case decode_frames(websocket, data) do
      {:ok, websocket, frames} ->
        state = %{state | websocket: websocket}
        state = state |> count_partial(data, frames) |> frames(ref, frames)
        received(state, responses)

      {:error, websocket, reason} ->
        lost(%{state | websocket: websocket}, reason, @protocol_error)
    end
  end

  defp received(%{ref: ref} = state, [{:error, ref, reason} | _responses]),
    do: lost(state, reason)

  defp received(state, [_response | responses]), do: received(state, responses)

  defp count_partial(state, data, []),
    do: %{state | partial_bytes: state.partial_bytes + data.size}

  defp count_partial(state, _data, _frames), do: %{state | partial_bytes: 0}

  defp frames(%{partial_bytes: bytes} = state, _ref, [])
       when bytes > @max_message_bytes + @frame_overhead_bytes,
       do: lost(state, :too_large, @too_large)

  defp frames(state, _ref, []), do: state

  defp frames(%{ref: ref} = state, ref, [frame | frames]),
    do: state |> frame(frame) |> frames(ref, frames)

  defp frames(state, _lost_ref, _frames), do: state

  defp frame(state, {:text, %{size: size}}) when size > @max_message_bytes,
    do: lost(state, :too_large, @too_large)

  defp frame(state, {:text, text}) do
    case parse(text) do
      {:ok, message} ->
        message(state, message)

      {:error, %Error{} = error} ->
        reply(state, error)

      {:error, :invalid_response} ->
        lost(state, :broken_reply, @protocol_error)
    end
  end

  defp frame(state, {:binary, _data}), do: lost(state, :binary_message, @unsupported_data)
  defp frame(state, {:ping, data}), do: push(state, {:pong, data})
  defp frame(state, {:pong, _data}), do: state
  defp frame(state, {:close, code, _reason}), do: lost(state, {:closed, code}, @normal)

  defp frame(state, {:error, :invalid_utf8}), do: lost(state, :invalid_utf8, @invalid_payload)

  defp frame(state, {:error, reason}), do: lost(state, reason, @protocol_error)

  defp message(state, %Request{id: id, method: method, params: params}) do
    case state.handlers do
      %{^method => handler} -> handle(state, id, handler, method, params)
      _unknown -> reply(state, Error.new(id, :method_not_found))
    end
  end

  defp message(state, %Notification{}), do: state

  defp message(%{stage: :initializing, initialize_id: id} = state, %Result{id: id} = result) do
    case Protocol.announced(result.result) do
      {:ok, announced} ->
        initialized(state, announced)

      {:error, :unsupported_version} ->
        lost(state, :unsupported_version, @unsupported_protocol_version)

      {:error, :malformed} ->
        Logger.warning(
          "Extension #{state.identifier} answered initialize with a malformed result"
        )

        lost(state, :malformed_initialize, @protocol_error)
    end
  end

  defp message(%{stage: :initializing, initialize_id: id} = state, %Error{id: id} = error) do
    Logger.warning(
      "Extension #{state.identifier} refused initialize with error #{error.code}: #{inspect(error.message)}"
    )

    code = if error.code == -32_000, do: @unsupported_protocol_version, else: @protocol_error
    lost(state, :initialize_refused, code)
  end

  defp message(state, %type{id: id} = message) when type in [Result, Error] do
    {entry, pending} = Map.pop(state.pending, id)

    with {from, timer} <- entry do
      Process.cancel_timer(timer)
      GenServer.reply(from, outcome(message))
    end

    %{state | pending: pending}
  end

  defp handle(state, id, handler, method, params) do
    identifier = state.identifier

    task =
      Task.Supervisor.async_nolink(state.tasks, fn ->
        handler.handle_request(identifier, method, params)
      end)

    %{state | handling: Map.put(state.handling, task.ref, id)}
  end

  defp answer(state, id, answer) do
    message =
      case answer do
        {:ok, result} -> %Result{id: id, result: result}
        {:error, code, text} -> %Error{id: id, code: code, message: text}
        {:error, code, text, data} -> %Error{id: id, code: code, message: text, data: data}
      end

    text = encode_answer(message)

    if text.size > @max_message_bytes,
      do: reply(state, Error.new(id, :internal_error)),
      else: push(state, {:text, text})
  end

  defp encode_answer(%Result{} = message) do
    guarded(fn ->
      %{message | result: Redacted.reveal(message.result)} |> JSONRPC.encode() |> Redacted.wrap()
    end)
  end

  defp encode_answer(message), do: message |> JSONRPC.encode() |> Redacted.wrap()

  defp too_large?(text), do: byte_size(text) > @max_message_bytes

  defp outcome(%Result{result: result}), do: {:ok, result}
  defp outcome(%Error{} = error), do: {:error, error}

  defp initialize(state) do
    id = state.next_id
    Process.send_after(self(), {:initialize_timeout, state.ref}, state.timings.initialize)
    Process.send_after(self(), {:ping, state.ref}, state.timings.ping)

    request = %Request{
      id: id,
      method: "initialize",
      params: Protocol.initialize_params(state.identifier)
    }

    state = %{
      state
      | stage: :initializing,
        initialize_id: id,
        next_id: id + 1,
        received_at: now()
    }

    push(state, {:text, JSONRPC.encode(request)})
  end

  defp initialized(state, announced) do
    report(state, {:up, announced})
    Process.send_after(self(), {:stable, state.ref}, state.timings.stable)
    %{state | stage: :up}
  end

  defp reply(state, message), do: push(state, {:text, JSONRPC.encode(message)})

  defp push(%{conn: nil} = state, _frame), do: state

  defp push(state, frame) do
    case send_frame(state, frame) do
      {:ok, state} -> state
      {:error, state, reason} -> lost(state, reason)
    end
  end

  defp send_frame(state, frame) do
    guarded(fn ->
      case WebSocket.encode(Redacted.reveal(state.websocket), reveal_frame(frame)) do
        {:ok, websocket, data} ->
          state = %{state | websocket: Redacted.wrap(websocket)}

          case WebSocket.stream_request_body(Redacted.reveal(state.conn), state.ref, data) do
            {:ok, conn} -> {:ok, %{state | conn: Redacted.wrap(conn)}}
            {:error, conn, reason} -> {:error, %{state | conn: Redacted.wrap(conn)}, reason}
          end

        {:error, websocket, reason} ->
          {:error, %{state | websocket: Redacted.wrap(websocket)}, tag(reason)}
      end
    end)
  end

  defp reveal_frame({:text, text}), do: {:text, Redacted.reveal(text)}
  defp reveal_frame(frame), do: frame

  defp lost(state, reason, close_code \\ nil) do
    Logger.debug("No connection with Extension #{state.identifier}: #{inspect(reason)}")
    disconnect(state, close_code)
    report(state, :down)
    retry_later(%{disconnected(state) | pending: %{}})
  end

  defp retry_later(state) do
    Process.send_after(self(), :connect, retry_delay(state))
    %{state | retries: state.retries + 1}
  end

  defp disconnect(state, close_code) do
    for {_id, {from, timer}} <- state.pending do
      Process.cancel_timer(timer)
      GenServer.reply(from, {:error, :not_connected})
    end

    if state.websocket && close_code, do: send_frame(state, {:close, close_code, ""})
    if state.conn, do: guarded(fn -> Mint.HTTP.close(Redacted.reveal(state.conn)) end)
  end

  defp report(state, status) do
    Registry.update_value(state.registry, state.registry_key, fn _ -> status end)
    tell_connection_manager(state, {:extension_status, state.identifier})
  end

  defp tell_connection_manager(state, message) do
    if connection_manager = Process.whereis(state.connection_manager),
      do: send(connection_manager, message)
  end

  defp retry_delay(%{retries: 0}), do: 0

  defp retry_delay(%{retries: retries, timings: timings}),
    do: min(timings.first_retry * Integer.pow(2, min(retries - 1, 20)), timings.max_retry)

  defp now, do: System.monotonic_time(:millisecond)
end
