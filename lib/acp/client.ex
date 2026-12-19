defmodule ACP.Client do
  @moduledoc "A sequential ACP session with agent requests and ordered usage reporting."

  alias ACP.Connection
  alias ACP.Error
  alias ACP.PendingToolCalls
  alias ACP.SessionSettings
  alias JSONRPC.Notification
  alias JSONRPC.Request
  alias JSONRPC.Result

  @initialize_request_id 1
  @new_session_request_id 2
  @max_agent_message_bytes 1_048_576

  def with_session(transport, cwd, mcp_server_ids, request_handler, fun, opts \\ []) do
    timeout = Keyword.get(opts, :timeout, 20_000)
    settings = Keyword.get(opts, :session_settings, %SessionSettings{})

    Connection.with_transport(transport, opts, fn connection ->
      client = %{
        connection: connection,
        request_handler: discovery_handler(request_handler),
        session_id: nil,
        observer: nil,
        tool_call_seen?: false,
        pending_tool_calls: %{}
      }

      with {:ok, session} <- new_session(client, cwd, mcp_server_ids, settings, timeout) do
        fun.(%{session | request_handler: request_handler})
      end
    end)
  end

  defp new_session(client, cwd, mcp_server_ids, settings, timeout) do
    initialize_request = %{protocolVersion: 1, clientCapabilities: %{}}
    mcp_servers = Enum.map(mcp_server_ids, &%{type: "acp", name: &1, serverId: &1})

    with {:ok, %{"protocolVersion" => 1} = initialize_response, _, _} <-
           request(client, @initialize_request_id, "initialize", initialize_request, timeout),
         agent_capabilities = initialize_response["agentCapabilities"] || %{},
         true <-
           mcp_servers == [] or get_in(agent_capabilities, ["mcpCapabilities", "acp"]) == true,
         session_capabilities = agent_capabilities["sessionCapabilities"] || %{},
         {new_session_request, prompt_instructions} =
           SessionSettings.new_session_request(settings, session_capabilities, %{
             cwd: cwd,
             mcpServers: mcp_servers
           }),
         {:ok, %{"sessionId" => session_id} = new_session_response, _, _}
         when is_binary(session_id) <-
           request(client, @new_session_request_id, "session/new", new_session_request, timeout),
         session = %{client | session_id: session_id},
         :ok <- set_session_title(session, settings.title, session_capabilities, timeout),
         :ok <-
           SessionSettings.apply_config_options(
             settings,
             new_session_response["configOptions"],
             fn config_id, value ->
               set_session_config_option(session, config_id, value, timeout)
             end
           ) do
      {:ok, Map.put(session, :prompt_instructions, prompt_instructions)}
    else
      {:unsupported, _} = error -> error
      false -> {:error, :mcp_unsupported}
      {:error, _} = error -> error
      _ -> {:error, :invalid_response}
    end
  end

  defp set_session_title(session, title, %{"title" => title_capabilities}, timeout)
       when is_map(title_capabilities) and is_binary(title) do
    set_session_title_request = %{sessionId: session.session_id, title: title}

    case request(session, "title", "session/set_title", set_session_title_request, timeout) do
      {:ok, %{"title" => ^title}, _, _} -> :ok
      _ -> {:unsupported, "Agent could not confirm the session title"}
    end
  end

  defp set_session_title(_, _, _, _), do: :ok

  defp set_session_config_option(session, config_id, value, timeout) do
    set_session_config_option_request = %{
      sessionId: session.session_id,
      configId: config_id,
      type: "select",
      value: value
    }

    request(
      session,
      "configure:" <> config_id,
      "session/set_config_option",
      set_session_config_option_request,
      timeout
    )
  end

  defp discovery_handler(nil), do: nil

  defp discovery_handler(request_handler) do
    fn
      "mcp/message", %{"method" => method} = params
      when method in ["server/discover", "tools/list"] ->
        request_handler.("mcp/message", params)

      "session/request_permission", _ ->
        :cancelled

      _, _ ->
        {:error, -32_601, "Session configuration incomplete"}
    end
  end

  def prompt(session, text, prompt_turn, opts \\ []) do
    timeout = Keyword.get(opts, :timeout, 120_000)
    session = %{session | observer: opts[:observer]}
    prompt_request = %{sessionId: session.session_id, prompt: [%{type: "text", text: text}]}

    request_id = @new_session_request_id + prompt_turn

    case request(session, request_id, "session/prompt", prompt_request, timeout) do
      {:ok, %{"stopReason" => "end_turn"} = prompt_response, agent_message, observer_state}
      when agent_message != "" or session.request_handler != nil ->
        response = %{text: agent_message, usage: prompt_response["usage"]}

        {:ok,
         if(session.observer,
           do: Map.put(response, :observer_state, observer_state),
           else: response
         )}

      {:ok, %{"stopReason" => stop_reason}, agent_message, observer_state}
      when session.observer != nil and
             stop_reason in ["cancelled", "refusal", "max_tokens", "max_turn_requests"] ->
        {:failed,
         %{
           cause: :incomplete,
           text: agent_message,
           tool_call_seen?: false,
           observer_state: observer_state
         }}

      {:ok, %{"stopReason" => stop_reason}, _, _} ->
        {:error, {:incomplete, stop_reason}}

      {kind, _} = failure when kind in [:interrupted, :failed, :error] ->
        failure

      _ ->
        {:error, :invalid_response}
    end
  end

  def await_interrupt(session, timeout),
    do: Connection.await_interrupt(session.connection, timeout)

  defp request(client, request_id, method, params, timeout) do
    message = %Request{id: request_id, method: method, params: params}

    with :ok <- Connection.write(client.connection, message) do
      await_response(client, request_id, System.monotonic_time(:millisecond) + timeout, [], 0)
    end
  end

  defp await_response(client, request_id, deadline, chunks, bytes) do
    remaining = deadline - System.monotonic_time(:millisecond)

    message =
      if remaining > 0,
        do: Connection.read(client.connection, remaining),
        else: {:error, :timeout}

    case message do
      :interrupted ->
        {:interrupted, agent_message_text(chunks)}

      {:error, _} = error ->
        error

      %Result{id: ^request_id, result: result} when is_map(result) ->
        {:ok, result, agent_message_text(chunks), finish_prompt_turn(client, result["usage"])}

      %JSONRPC.Error{id: ^request_id, code: error_code, message: error_message} ->
        failed_response(client, error_code, error_message, chunks)

      %Request{id: agent_request_id, method: method, params: params}
      when is_function(client.request_handler, 2) and is_map(params) ->
        case answer_agent_request(client, agent_request_id, method, params, deadline) do
          {:ok, client, deadline} ->
            await_response(client, request_id, deadline, chunks, bytes)

          error ->
            error
        end

      other ->
        handle_notification(other, client, request_id, deadline, chunks, bytes)
    end
  end

  defp handle_notification(
         %Notification{
           method: "session/update",
           params: %{"sessionId" => session_id, "update" => session_update}
         },
         %{session_id: session_id} = client,
         request_id,
         deadline,
         chunks,
         bytes
       )
       when is_binary(session_id) do
    client = handle_session_update(client, session_update)
    message_chunk = agent_message_chunk(session_update)

    continue_unless_too_large(
      client,
      request_id,
      deadline,
      [message_chunk | chunks],
      bytes + byte_size(message_chunk)
    )
  end

  defp handle_notification(
         %Notification{method: "_" <> _ = method, params: %{"sessionId" => session_id} = params},
         %{session_id: session_id} = client,
         request_id,
         deadline,
         chunks,
         bytes
       )
       when is_binary(session_id) do
    client = observe(client, {:extension, method, params})
    await_response(client, request_id, deadline, chunks, bytes)
  end

  defp handle_notification(
         %Notification{method: "_" <> _, params: %{"sessionId" => _}},
         %{session_id: session_id},
         _request_id,
         _deadline,
         _chunks,
         _bytes
       )
       when is_binary(session_id), do: {:error, :invalid_response}

  defp handle_notification(
         %Notification{method: method},
         client,
         request_id,
         deadline,
         chunks,
         bytes
       )
       when method != "session/update" or request_id == @new_session_request_id,
       do: await_response(client, request_id, deadline, chunks, bytes)

  defp handle_notification(_message, _client, _request_id, _deadline, _chunks, _bytes),
    do: {:error, :invalid_response}

  defp continue_unless_too_large(_client, _request_id, _deadline, _chunks, bytes)
       when bytes > @max_agent_message_bytes, do: {:error, :too_large}

  defp continue_unless_too_large(client, request_id, deadline, chunks, bytes),
    do: await_response(client, request_id, deadline, chunks, bytes)

  defp failed_response(%{session_id: session_id} = client, error_code, error_message, chunks) do
    if session_id && client.observer do
      {:failed,
       %{
         cause: Error.classify(error_code, error_message),
         text: agent_message_text(chunks),
         tool_call_seen?: client.tool_call_seen?,
         observer_state: finish_prompt_turn(client, nil)
       }}
    else
      {:error, {:rpc, error_code}}
    end
  end

  defp answer_agent_request(client, agent_request_id, method, params, deadline) do
    {outcome, deadline} = handle_agent_request(client, method, params, deadline)

    with :ok <-
           Connection.write(client.connection, client_response(agent_request_id, outcome)) do
      tool_call_seen? =
        client.tool_call_seen? or
          (method == "mcp/message" and params["method"] == "tools/call")

      {:ok, %{client | tool_call_seen?: tool_call_seen?}, deadline}
    end
  end

  defp client_response(request_id, {:mcp, result}),
    do: %Result{id: request_id, result: %{result: result}}

  defp client_response(request_id, :cancelled),
    do: %Result{id: request_id, result: %{outcome: %{outcome: "cancelled"}}}

  defp client_response(request_id, {:selected, option_id}),
    do: %Result{id: request_id, result: %{outcome: %{outcome: "selected", optionId: option_id}}}

  defp client_response(request_id, {:error, error_code, error_message}),
    do: %JSONRPC.Error{id: request_id, code: error_code, message: error_message}

  defp handle_agent_request(
         %{session_id: session_id} = client,
         "session/request_permission" = method,
         %{"sessionId" => session_id} = request_params,
         deadline
       )
       when is_binary(session_id) do
    requested_at = System.monotonic_time(:millisecond)

    permission_request =
      PendingToolCalls.enrich_permission_request(request_params, client.pending_tool_calls)

    permission_outcome = client.request_handler.(method, permission_request)

    {permission_outcome, deadline + System.monotonic_time(:millisecond) - requested_at}
  end

  defp handle_agent_request(_, "session/request_permission", _, deadline),
    do: {:cancelled, deadline}

  defp handle_agent_request(client, method, request_params, deadline),
    do: {client.request_handler.(method, request_params), deadline}

  defp agent_message_text(chunks),
    do: chunks |> Enum.reverse() |> IO.iodata_to_binary() |> String.trim()

  defp finish_prompt_turn(%{observer: nil}, _usage), do: nil

  defp finish_prompt_turn(%{observer: {observer_state, fun}}, usage),
    do: fun.(observer_state, {:end_turn, usage})

  defp handle_session_update(client, %{"sessionUpdate" => session_update_kind} = session_update)
       when session_update_kind in ["tool_call", "tool_call_update"] do
    %{
      client
      | tool_call_seen?: true,
        pending_tool_calls: PendingToolCalls.update(client.pending_tool_calls, session_update)
    }
  end

  defp handle_session_update(
         client,
         %{"sessionUpdate" => "usage_update", "cost" => cost} = session_update
       ) do
    observe(client, {:cost, cost, session_update["_meta"]})
  end

  defp handle_session_update(client, _), do: client

  defp observe(%{observer: nil} = client, _event), do: client

  defp observe(%{observer: {observer_state, fun}} = client, event),
    do: %{client | observer: {fun.(observer_state, event), fun}}

  defp agent_message_chunk(%{
         "sessionUpdate" => "agent_message_chunk",
         "content" => %{"type" => "text", "text" => text}
       })
       when is_binary(text), do: text

  defp agent_message_chunk(_), do: ""
end
