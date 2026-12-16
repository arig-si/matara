defmodule ACP.Client do
  @moduledoc "A sequential ACP session with tool callbacks and ordered usage reporting."

  alias ACP.Connection
  alias ACP.Failure
  alias ACP.PendingTools
  alias ACP.SessionSettings

  @limit 1_048_576

  def with_session(transport, cwd, servers, handler, fun, opts \\ []) do
    timeout = Keyword.get(opts, :timeout, 20_000)
    config = Keyword.get(opts, :config, %SessionSettings{})

    Connection.with_transport(transport, opts, fn connection ->
      run(connection, cwd, servers, handler, fun, config, timeout)
    end)
  end

  defp run(connection, cwd, servers, handler, fun, config, timeout) do
    client = %{
      connection: connection,
      handler: discovery(handler),
      session: nil,
      observer: nil,
      acted: false,
      calls: %{}
    }

    init = %{protocolVersion: 1, clientCapabilities: %{}}
    mcp = Enum.map(servers, &%{type: "acp", name: &1, serverId: &1})

    with {:ok, %{"protocolVersion" => 1} = hello, _, _} <-
           request(client, 1, "initialize", init, timeout),
         true <-
           servers == [] or
             get_in(hello, ["agentCapabilities", "mcpCapabilities", "acp"]) == true,
         {params, fallback} =
           SessionSettings.prepare(config, hello, %{cwd: cwd, mcpServers: mcp}),
         {:ok, %{"sessionId" => id} = response, _, _} when is_binary(id) <-
           request(client, 2, "session/new", params, timeout),
         session = %{client | session: id},
         :ok <- set_title(session, config, hello, timeout),
         :ok <-
           SessionSettings.configure(config, response, fn key, value ->
             option = %{sessionId: id, configId: key, type: "select", value: value}
             request(session, "configure:" <> key, "session/set_config_option", option, timeout)
           end) do
      fun.(Map.merge(session, %{instructions: fallback, handler: handler}))
    else
      {:unsupported, _} = error -> error
      false -> {:error, :mcp_unsupported}
      {:error, _} = error -> error
      _ -> {:error, :invalid_response}
    end
  end

  defp set_title(
         session,
         %SessionSettings{title: title},
         %{"agentCapabilities" => %{"sessionCapabilities" => %{"title" => capability}}},
         timeout
       )
       when is_map(capability) and is_binary(title) do
    params = %{sessionId: session.session, title: title}

    case request(session, "title", "session/set_title", params, timeout) do
      {:ok, %{"title" => ^title}, _, _} -> :ok
      _ -> {:unsupported, "Harness could not confirm the session title"}
    end
  end

  defp set_title(_, _, _, _), do: :ok

  defp discovery(nil), do: nil

  defp discovery(handler) do
    fn
      "mcp/message", %{"method" => method} = params
      when method in ["server/discover", "tools/list"] ->
        handler.("mcp/message", params)

      "session/request_permission", _ ->
        :cancelled

      _, _ ->
        {:error, -32_601, "Harness configuration incomplete"}
    end
  end

  def prompt(client, text, turn, opts \\ []) do
    timeout = Keyword.get(opts, :timeout, 120_000)
    client = %{client | observer: opts[:observer]}
    params = %{sessionId: client.session, prompt: [%{type: "text", text: text}]}

    case request(client, turn + 2, "session/prompt", params, timeout) do
      {:ok, %{"stopReason" => "end_turn"} = result, reply, state}
      when reply != "" or client.handler != nil ->
        answer = %{text: reply, usage: result["usage"]}
        {:ok, if(client.observer, do: Map.put(answer, :state, state), else: answer)}

      {:ok, %{"stopReason" => reason}, reply, state}
      when client.observer != nil and
             reason in ["cancelled", "refusal", "max_tokens", "max_turn_requests"] ->
        {:failed, %{cause: :incomplete, text: reply, acted: false, state: state}}

      {:ok, %{"stopReason" => reason}, _, _} ->
        {:error, {:incomplete, reason}}

      {kind, _} = failure when kind in [:interrupted, :failed, :error] ->
        failure

      _ ->
        {:error, :invalid_response}
    end
  end

  def await_interrupt(client, timeout), do: Connection.await_interrupt(client.connection, timeout)

  defp request(client, id, method, params, timeout) do
    message = %{jsonrpc: "2.0", id: id, method: method, params: params}

    with :ok <- Connection.write(client.connection, message) do
      read(client, id, System.monotonic_time(:millisecond) + timeout, [], 0)
    end
  end

  defp read(%{session: session} = client, id, deadline, chunks, size) do
    remaining = deadline - System.monotonic_time(:millisecond)

    frame =
      if remaining > 0,
        do: Connection.read(client.connection, remaining),
        else: {:error, :timeout}

    case frame do
      :interrupted ->
        {:interrupted, reply_text(chunks)}

      {:error, _} = error ->
        error

      {:result, result, ^id} when is_map(result) ->
        {:ok, result, reply_text(chunks), finish_turn(client, result["usage"])}

      {:error, %{"code" => code} = error, ^id} ->
        if session && client.observer do
          {:failed,
           %{
             cause: Failure.classify(code, error["message"]),
             text: reply_text(chunks),
             acted: client.acted,
             state: finish_turn(client, nil)
           }}
        else
          {:error, {:rpc, code}}
        end

      {:request, method, params, callback}
      when is_function(client.handler, 2) and is_map(params) ->
        {reply, deadline} = callback(client, method, params, deadline)

        with :ok <- Connection.write(client.connection, response(callback, reply)) do
          acted = client.acted or (method == "mcp/message" and params["method"] == "tools/call")
          read(%{client | acted: acted}, id, deadline, chunks, size)
        end

      {:notification, "session/update", %{"sessionId" => ^session, "update" => update}}
      when is_binary(session) ->
        client = update_session(client, update)
        chunk = text(update)
        total = size + byte_size(chunk)

        if total > @limit,
          do: {:error, :too_large},
          else: read(client, id, deadline, [chunk | chunks], total)

      {:notification, "_" <> _ = method, %{"sessionId" => ^session} = params}
      when is_binary(session) ->
        read(observe(client, {:extension, method, params}), id, deadline, chunks, size)

      {:notification, "_" <> _, %{"sessionId" => _}} when is_binary(session) ->
        {:error, :invalid_response}

      {:notification, name, _} when name != "session/update" or id == 2 ->
        read(client, id, deadline, chunks, size)

      _ ->
        {:error, :invalid_response}
    end
  end

  defp response(id, {:mcp, result}), do: success(id, %{result: result})

  defp response(id, :cancelled), do: success(id, %{outcome: %{outcome: "cancelled"}})

  defp response(id, {:selected, option}),
    do: success(id, %{outcome: %{outcome: "selected", optionId: option}})

  defp response(id, {:error, code, message}),
    do: %{jsonrpc: "2.0", id: id, error: %{code: code, message: message}}

  defp success(id, result), do: %{jsonrpc: "2.0", id: id, result: result}

  defp callback(
         %{session: session} = client,
         "session/request_permission" = method,
         %{"sessionId" => session} = params,
         deadline
       )
       when is_binary(session) do
    started = System.monotonic_time(:millisecond)
    reply = client.handler.(method, PendingTools.enrich(params, client.calls))
    {reply, deadline + System.monotonic_time(:millisecond) - started}
  end

  defp callback(_, "session/request_permission", _, deadline), do: {:cancelled, deadline}

  defp callback(client, method, params, deadline), do: {client.handler.(method, params), deadline}

  defp reply_text(chunks), do: chunks |> Enum.reverse() |> IO.iodata_to_binary() |> String.trim()

  defp finish_turn(client, usage) do
    client = observe(client, {:end_turn, usage})
    if client.observer, do: elem(client.observer, 0)
  end

  defp update_session(client, %{"sessionUpdate" => kind} = update)
       when kind in ["tool_call", "tool_call_update"] do
    %{client | acted: true, calls: PendingTools.track(client.calls, update)}
  end

  defp update_session(client, %{"sessionUpdate" => "usage_update", "cost" => cost} = update) do
    observe(client, {:cost, cost, update["_meta"]})
  end

  defp update_session(client, _), do: client

  defp observe(%{observer: nil} = client, _event), do: client

  defp observe(%{observer: {state, fun}} = client, event),
    do: %{client | observer: {fun.(state, event), fun}}

  defp text(%{
         "sessionUpdate" => "agent_message_chunk",
         "content" => %{"type" => "text", "text" => text}
       })
       when is_binary(text), do: text

  defp text(_), do: ""
end
