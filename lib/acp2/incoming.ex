defmodule ACP2.Incoming do
  @moduledoc false
  import ACP2.Client, only: [take: 3]
  import Ecto.Changeset, only: [apply_action: 2]

  alias ACP2.ConfigOptionUpdate
  alias ACP2.InitializeResponse
  alias ACP2.McpRequest
  alias ACP2.MessageChunk
  alias ACP2.MessageUpdate
  alias ACP2.NewSessionResponse
  alias ACP2.PermissionRequest
  alias ACP2.PromptResponse
  alias ACP2.ResumeSessionResponse
  alias ACP2.SessionNotification
  alias ACP2.SetConfigOptionResponse
  alias ACP2.StateUpdate
  alias ACP2.ToolCallUpdate
  alias ACP2.UsageUpdate
  alias JSONRPC.Error
  alias JSONRPC.Notification
  alias JSONRPC.Request
  alias JSONRPC.Result

  @resource_not_found -32_002

  @responses %{
    initialize: %InitializeResponse{},
    new_session: %NewSessionResponse{},
    resume_session: %ResumeSessionResponse{},
    set_config_option: %SetConfigOptionResponse{},
    prompt: %PromptResponse{}
  }

  @updates %{
    "agent_message" => %MessageUpdate{},
    "agent_message_chunk" => %MessageChunk{},
    "config_option_update" => %ConfigOptionUpdate{},
    "state_update" => %StateUpdate{},
    "tool_call_update" => %ToolCallUpdate{},
    "usage_update" => %UsageUpdate{}
  }

  def handle(client, %Result{id: id, result: result}) do
    case take(client, :pending_requests, id) do
      {:ok, request, client} -> answered(client, request, result)
      :error -> {client, [], []}
    end
  end

  def handle(client, %Error{id: id} = error) do
    case take(client, :pending_requests, id) do
      {:ok, request, client} -> failed(client, request, error)
      :error -> {client, [], []}
    end
  end

  def handle(client, %Request{id: id, method: "mcp/message", params: params}) do
    with {:ok, request} <- parse(%McpRequest{id: id}, params),
         :ok <- check_server(client, request),
         :ok <- check_new(client, request) do
      client = %{client | mcp_requests: [request | client.mcp_requests]}
      {client, [], [{:mcp_requested, id, request}]}
    else
      {:error, :unknown_server} ->
        error = %Error{id: id, code: @resource_not_found, message: "Resource not found"}
        {client, [error], []}

      {:error, _malformed_or_duplicate} ->
        {client, [Error.new(id, :invalid_params)], []}
    end
  end

  def handle(client, %Request{id: id, method: "session/request_permission", params: params}) do
    case parse(%PermissionRequest{id: id}, params) do
      {:ok, request} ->
        client = %{client | permission_requests: [request | client.permission_requests]}
        {client, [], [{:permission_requested, id, request}]}

      {:error, _changeset} ->
        {client, [Error.new(id, :invalid_params)], []}
    end
  end

  def handle(client, %Request{id: id}), do: {client, [Error.new(id, :method_not_found)], []}

  def handle(%{session_id: session_id} = client, %Notification{
        method: "session/update",
        params: params
      }) do
    with {:ok, %{session_id: ^session_id, update: %{"session_update" => kind} = attrs}} <-
           parse(%SessionNotification{}, params),
         {:ok, update} <- Map.fetch(@updates, kind),
         {:ok, update} <- parse(update, attrs) do
      updated(client, update)
    else
      _other_session_or_unused -> {client, [], []}
    end
  end

  def handle(client, %Notification{}), do: {client, [], []}

  defp parse(%schema{} = struct, %{} = attrs),
    do: struct |> schema.changeset(attrs) |> apply_action(:parse)

  defp parse(_struct, _not_an_object), do: {:error, :malformed}

  defp check_server(client, request),
    do: if(request.server_id in client.mcp_server_ids, do: :ok, else: {:error, :unknown_server})

  defp check_new(client, %{server_id: server_id, request_id: request_id}) do
    if Enum.any?(
         client.mcp_requests,
         &match?(%{server_id: ^server_id, request_id: ^request_id}, &1)
       ),
       do: {:error, :duplicate},
       else: :ok
  end

  defp answered(client, %{method: :initialize} = request, %{"protocol_version" => version})
       when is_integer(version) and version != 2,
       do: failed(client, request, {:unsupported_version, version})

  defp answered(client, request, result) do
    case parse(@responses[request.method], result) do
      {:ok, response} -> succeeded(client, request, response)
      {:error, _malformed} -> failed(client, request, :invalid_response)
    end
  end

  defp succeeded(client, _request, %InitializeResponse{capabilities: capabilities}) do
    client = %{client | phase: :initialized, capabilities: capabilities}
    {client, [], [{:initialized, capabilities}]}
  end

  defp succeeded(client, _request, %NewSessionResponse{} = response),
    do: session_ready(%{client | session_id: response.session_id}, response.config_options)

  defp succeeded(client, _request, %ResumeSessionResponse{config_options: options}),
    do: session_ready(client, options)

  defp succeeded(client, request, %SetConfigOptionResponse{config_options: options}),
    do:
      {%{client | config_options: options}, [],
       [{:config_option_set, request.config_id, options}]}

  defp succeeded(client, request, %PromptResponse{message_id: message_id}),
    do: {client, [], [{:prompt_inserted, request.id, message_id}]}

  defp session_ready(client, options) do
    client = %{client | phase: :session_open, config_options: options}
    {client, [], [{:session_ready, client.session_id, options}]}
  end

  defp failed(client, %{method: :prompt, id: id}, %Error{} = error),
    do: {client, [], [{:prompt_rejected, id, error}]}

  defp failed(client, %{method: method}, error) when method in [:new_session, :resume_session] do
    client = %{client | phase: :initialized, session_id: nil, state: :idle}
    {client, [], [{:request_failed, method, error}]}
  end

  defp failed(client, %{method: method}, error),
    do: {client, [], [{:request_failed, method, error}]}

  defp updated(%{state: state} = client, %StateUpdate{state: state}), do: {client, [], []}

  defp updated(client, %StateUpdate{state: state} = update),
    do: {%{client | state: state}, [], [{:state_changed, update}]}

  defp updated(client, %UsageUpdate{cost: nil}), do: {client, [], []}
  defp updated(client, %UsageUpdate{cost: cost}), do: {client, [], [{:cost_reported, cost}]}

  defp updated(client, %ConfigOptionUpdate{config_options: options}),
    do: {%{client | config_options: options}, [], []}

  defp updated(client, %MessageChunk{content: %{"type" => "text", "text" => text}} = chunk)
       when is_binary(text), do: {client, [], [{:text_added, chunk.message_id, text}]}

  defp updated(client, %MessageChunk{}), do: {client, [], []}
  defp updated(client, %MessageUpdate{content: nil}), do: {client, [], []}

  defp updated(client, %MessageUpdate{message_id: message_id, content: content}) do
    text =
      for %{"type" => "text", "text" => text} when is_binary(text) <- content, into: "", do: text

    {client, [], [{:text_replaced, message_id, text}]}
  end

  defp updated(client, %ToolCallUpdate{tool_call_id: id}), do: {client, [], [{:tool_called, id}]}
end
