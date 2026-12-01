defmodule MataraWeb.Mcp.Upstream do
  @moduledoc false

  alias Matara.Work.Item
  alias Mint.HTTP

  @pipeline_buffer_limit 64 * 1024

  # The worker owns the upstream socket so the relay can observe caller and
  # item termination even while Mint is blocked connecting, writing or reading.
  def exchange(conn, item_id, url, headers, body, respond) do
    uri = URI.parse(url)
    target = target(uri, conn.query_string)

    with true <- valid_target?(target),
         downstream when downstream != :closed <- watch_downstream(conn) do
      relay = Process.alias()

      {worker, monitor} =
        :erlang.spawn_opt(
          fn ->
            :ok = Item.subscribe_ended(item_id)
            request(relay, item_id, uri, conn.method, target, headers, body)
          end,
          [:link, :monitor]
        )

      exchange = %{
        worker: worker,
        monitor: monitor,
        relay: relay,
        item_id: item_id,
        downstream: downstream
      }

      result =
        try do
          receive_response(exchange, conn, nil, respond, :before_dispatch)
        after
          stop_relay_messages(relay)
          stop_worker(worker)
          Process.demonitor(monitor, [:flush])
          stop_watching(downstream)
        end

      preserve_pipeline(result, downstream)
    else
      false -> {:before_dispatch, conn}
      :closed -> disconnected(conn)
    end
  end

  # Mint keeps request values out of Finch telemetry and sends exactly once.
  defp stop_relay_messages(relay) do
    Process.unalias(relay)

    receive do
      {^relay, _message} -> :ok
    after
      0 -> :ok
    end
  end

  defp request(relay, item_id, uri, method, target, headers, body) do
    case connect(uri) do
      {:ok, upstream} ->
        try do
          send(relay, {relay, :connected})

          receive do
            {^relay, :dispatch} ->
              dispatch(upstream, relay, item_id, method, target, headers, body)

            {:work_item_ended, ^item_id} ->
              send(relay, {relay, {:item_ended, :before_dispatch}})
          end
        after
          HTTP.close(upstream)
        end

      _ ->
        send(relay, {relay, :before_dispatch})
    end
  end

  defp dispatch(upstream, relay, item_id, method, target, headers, body) do
    with {:ok, upstream, ref} <- start_request(upstream, method, target, headers, body) do
      # Read an early upstream response even if the server stops reading the
      # upload. Mint's request is registered once, with a known body length.
      writer = write_body(upstream, ref, body)

      try do
        read_response(upstream, HTTP.get_socket(upstream), relay, item_id)
      after
        if writer, do: stop_worker(writer)
      end
    else
      {:error, _upstream, %Mint.HTTPError{}} ->
        send(relay, {relay, :before_dispatch})

      _ ->
        # A failed transport write can have sent part or all of the request.
        send(relay, {relay, :after_dispatch})
    end
  end

  defp start_request(upstream, method, target, headers, "") do
    safely(fn -> HTTP.request(upstream, method, target, headers, "") end)
  end

  defp start_request(upstream, method, target, headers, body) do
    headers = [{"content-length", Integer.to_string(byte_size(body))} | headers]
    safely(fn -> HTTP.request(upstream, method, target, headers, :stream) end)
  end

  defp write_body(_upstream, _ref, ""), do: nil

  defp write_body(upstream, ref, body) do
    reader = self()

    spawn_link(fn ->
      case safely(fn -> HTTP.stream_request_body(upstream, ref, body) end) do
        {:ok, _upstream} -> :ok
        _ -> send(reader, :upload_failed)
      end
    end)
  end

  defp read_response(upstream, socket, relay, item_id) do
    receive do
      {tag, ^socket, _data} = message when tag in [:tcp, :ssl, :tcp_error, :ssl_error] ->
        stream_response(upstream, socket, relay, item_id, message)

      {tag, ^socket} = message when tag in [:tcp_closed, :ssl_closed] ->
        stream_response(upstream, socket, relay, item_id, message)

      :upload_failed ->
        send(relay, {relay, :after_dispatch})

      {:work_item_ended, ^item_id} ->
        notify_ended(relay)
    end
  end

  defp stream_response(upstream, socket, relay, item_id, message) do
    case safely(fn -> HTTP.stream(upstream, message) end) do
      {:ok, upstream, []} ->
        read_response(upstream, socket, relay, item_id)

      {:ok, upstream, events} ->
        send(relay, {relay, {:events, events, :more}})

        # Wait for the downstream to consume this batch before parsing any
        # more bytes. Item termination can interrupt downstream backpressure.
        receive do
          {^relay, :next} -> read_response(upstream, socket, relay, item_id)
          {:work_item_ended, ^item_id} -> notify_ended(relay)
        end

      {:error, _upstream, _reason, events} ->
        send(relay, {relay, {:events, events, :after_dispatch}})

      _ ->
        send(relay, {relay, :after_dispatch})
    end
  end

  defp notify_ended(relay), do: send(relay, {relay, {:item_ended, :after_dispatch}})

  defp stop_worker(pid) do
    Process.unlink(pid)
    Process.exit(pid, :kill)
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

  # A raw query can contain a literal percent. Check request-line boundaries
  # ourselves so Mint does not require the target to be percent-encoded.
  defp valid_target?(<<"/", _::binary>> = target) do
    not Enum.any?(:binary.bin_to_list(target), &(&1 <= 32 or &1 in [?#, 127]))
  end

  defp valid_target?(_target), do: false

  defp connect(%URI{scheme: scheme, host: host, port: port}) when scheme in ["http", "https"] do
    protocol = if scheme == "https", do: :https, else: :http

    safely(fn ->
      HTTP.connect(protocol, host, port,
        protocols: [:http1],
        log: false,
        skip_target_validation: true,
        transport_opts: [timeout: 20_000, inet6: true]
      )
    end)
  end

  defp receive_response(exchange, conn, status, respond, phase) do
    %{worker: worker, monitor: monitor, relay: relay, item_id: item_id, downstream: downstream} =
      exchange

    receive do
      {^relay, :connected} ->
        send(worker, {relay, :dispatch})
        receive_response(exchange, conn, status, respond, :after_dispatch)

      {^relay, result} when result in [:before_dispatch, :after_dispatch] ->
        {result, conn}

      {^relay, {:item_ended, worker_phase}} ->
        {{:item_ended, worker_phase}, conn}

      {:DOWN, ^monitor, :process, ^worker, _reason} ->
        {phase, conn}

      {^relay, {:events, events, next}} ->
        case handle_batch(events, conn, status, respond, next) do
          {:more, conn, status} when next == :more ->
            send(worker, {relay, :next})
            receive_response(exchange, conn, status, respond, phase)

          {:more, conn, _status} ->
            {:after_dispatch, conn}

          result ->
            result
        end

      {:work_item_ended, ^item_id} ->
        {{:item_ended, phase}, conn}

      {tag, other_socket, data}
      when tag in [:tcp, :ssl] and elem(downstream, 0) == :socket and
             elem(downstream, 1) == other_socket ->
        buffer_pipeline(exchange, conn, status, respond, phase, data)

      {tag, other_socket}
      when tag in [:tcp_closed, :ssl_closed] and elem(downstream, 0) == :socket and
             elem(downstream, 1) == other_socket ->
        disconnected(conn)

      {tag, other_socket, _reason}
      when tag in [:tcp_error, :ssl_error] and elem(downstream, 0) == :socket and
             elem(downstream, 1) == other_socket ->
        disconnected(conn)

      {:bandit, {:rst_stream, _code}} when elem(downstream, 0) == :stream ->
        disconnected(conn)

      {:DOWN, monitor, :process, _pid, _reason} when downstream == {:stream, monitor} ->
        disconnected(conn)
    end
  end

  # Mint can emit final headers in the same batch as a framing error. If
  # nothing has left yet, send the gateway error instead of committing them.
  defp handle_batch(events, %{state: :unset} = conn, status, respond, :after_dispatch) do
    if Enum.any?(events, &match?({:done, _}, &1)),
      do: handle_events(events, conn, status, respond),
      else: {:after_dispatch, conn}
  end

  defp handle_batch(events, conn, status, respond, _next),
    do: handle_events(events, conn, status, respond)

  defp handle_events([], conn, status, _respond), do: {:more, conn, status}

  defp handle_events([{:status, _ref, 101} | _], conn, _status, _respond),
    do: {:after_dispatch, conn}

  defp handle_events([{:status, _ref, status} | events], conn, _status, respond),
    do: handle_events(events, conn, status, respond)

  defp handle_events(
         [{:headers, _ref, headers} | events],
         %{state: :unset} = conn,
         status,
         respond
       )
       when is_integer(status) and status >= 200 do
    case safely(fn -> respond.(conn, status, headers) end) do
      %Plug.Conn{state: :sent} = sent -> {:ok, sent}
      %Plug.Conn{} = sent -> handle_events(events, sent, status, respond)
      :error -> disconnected(%{conn | status: status})
    end
  end

  defp handle_events(
         [{:data, _ref, data} | events],
         %{state: :chunked} = conn,
         status,
         respond
       ) do
    case safely(fn -> Plug.Conn.chunk(conn, data) end) do
      {:ok, conn} -> handle_events(events, conn, status, respond)
      _ -> disconnected(conn)
    end
  end

  defp handle_events([{:done, _ref} | _], conn, status, _respond)
       when is_integer(status) and status >= 200,
       do: {:ok, conn}

  defp handle_events([_informational_or_trailers | events], conn, status, respond),
    do: handle_events(events, conn, status, respond)

  # The request body has been read. Arm a single socket notification so an idle
  # upstream releases its connection when Bandit's downstream closes.
  defp watch_downstream(%{
         adapter: {Bandit.Adapter, %{transport: %Bandit.HTTP1.Socket{socket: socket}}}
       }) do
    case ThousandIsland.Socket.setopts(socket, active: :once) do
      :ok -> {:socket, socket.socket, socket}
      {:error, _reason} -> :closed
    end
  end

  defp watch_downstream(%{
         adapter: {Bandit.Adapter, %{transport: %Bandit.HTTP2.Stream{connection_pid: pid}}}
       }),
       do: {:stream, Process.monitor(pid)}

  defp watch_downstream(_conn), do: nil

  defp stop_watching({:socket, _raw, socket}),
    do: ThousandIsland.Socket.setopts(socket, active: false)

  defp stop_watching({:stream, monitor}), do: Process.demonitor(monitor, [:flush])
  defp stop_watching(nil), do: :ok

  defp buffer_pipeline(exchange, conn, status, respond, phase, data) do
    {:socket, _raw, socket} = exchange.downstream

    with {:ok, conn} <- append_pipeline(conn, data),
         :ok <- ThousandIsland.Socket.setopts(socket, active: :once) do
      receive_response(exchange, conn, status, respond, phase)
    else
      _ -> disconnected(conn)
    end
  end

  # The final upstream message can win the race with a pipelined packet
  # already delivered to this process. Give those bytes back to Bandit too.
  defp preserve_pipeline({outcome, conn} = result, {:socket, socket, _transport} = downstream)
       when outcome != :downstream_closed do
    receive do
      {tag, ^socket, data} when tag in [:tcp, :ssl] ->
        case append_pipeline(conn, data) do
          {:ok, conn} -> preserve_pipeline({outcome, conn}, downstream)
          :overflow -> disconnected(conn)
        end
    after
      0 -> result
    end
  end

  defp preserve_pipeline(result, _downstream), do: result

  defp append_pipeline(conn, data) do
    {Bandit.Adapter, %{transport: transport} = adapter} = conn.adapter
    buffer = [transport.buffer, data]

    if IO.iodata_length(buffer) <= @pipeline_buffer_limit do
      transport = %{transport | buffer: IO.iodata_to_binary(buffer)}
      {:ok, %{conn | adapter: {Bandit.Adapter, %{adapter | transport: transport}}}}
    else
      :overflow
    end
  end

  defp disconnected(conn), do: {:downstream_closed, conn}

  # Upstream client errors can embed the target and raw header values.
  defp safely(operation) do
    operation.()
  rescue
    _ -> :error
  catch
    :exit, _ -> :error
  end
end
