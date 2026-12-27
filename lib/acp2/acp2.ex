defmodule ACP2 do
  @moduledoc false
  import ACP2.Client, only: [request: 3, request: 4, take: 3]

  alias ACP2.Client
  alias ACP2.ConfigOption
  alias ACP2.Error
  alias ACP2.FieldNames
  alias ACP2.Implementation
  alias ACP2.Incoming
  alias ACP2.InitializeRequest
  alias ACP2.McpResponse
  alias ACP2.NewSessionRequest
  alias ACP2.PermissionOutcome
  alias ACP2.PermissionResponse
  alias ACP2.PromptRequest
  alias ACP2.ResumeSessionRequest
  alias ACP2.SetConfigOptionRequest
  alias ACP2.TextContent
  alias JSONRPC.Result

  def initialize(%Implementation{} = info),
    do: request(%Client{}, :initialize, %InitializeRequest{info: info})

  def new_session(%Client{} = client, %NewSessionRequest{} = params) do
    with :ok <- check_setup(client, params) do
      {client, message} = client |> open_session(params) |> request(:new_session, params)
      {:ok, client, message}
    end
  end

  def resume_session(%Client{} = client, %ResumeSessionRequest{} = params) do
    with :ok <- check_setup(client, params) do
      client = %{open_session(client, params) | session_id: params.session_id}
      {client, message} = request(client, :resume_session, params)
      {:ok, client, message}
    end
  end

  def set_config_option(%Client{phase: :session_open} = client, config_id, value) do
    with {:ok, option} <- find_option(client.config_options, config_id),
         :ok <- check_value(option, value) do
      params = %SetConfigOptionRequest{
        session_id: client.session_id,
        config_id: config_id,
        type: if(is_boolean(value), do: "boolean", else: "id"),
        value: value
      }

      {client, message} = request(client, :set_config_option, params, config_id)
      {:ok, client, message}
    end
  end

  def set_config_option(%Client{}, _config_id, _value), do: {:error, :no_session}

  def prompt(%Client{phase: :session_open} = client, text) do
    params = %PromptRequest{session_id: client.session_id, prompt: [%TextContent{text: text}]}
    {client, message} = request(client, :prompt, params)
    {:ok, client, message}
  end

  def prompt(%Client{}, _text), do: {:error, :no_session}

  def answer_mcp(%Client{} = client, id, answer) do
    case take(client, :mcp_requests, id) do
      {:ok, _request, client} ->
        {:ok, client, %Result{id: id, result: answer |> mcp_response() |> FieldNames.to_acp()}}

      :error ->
        {:error, :unknown_request}
    end
  end

  def answer_permission(%Client{} = client, id, answer) do
    case take(client, :permission_requests, id) do
      {:ok, _request, client} ->
        response = %PermissionResponse{outcome: permission_outcome(answer)}
        {:ok, client, %Result{id: id, result: FieldNames.to_acp(response)}}

      :error ->
        {:error, :unknown_request}
    end
  end

  def receive_message(%Client{} = client, text) do
    with {:ok, decoded} <- JSONRPC.decode(text),
         {:ok, message} <- JSONRPC.parse(decoded) do
      Incoming.handle(client, FieldNames.from_acp(message))
    else
      {:error, %JSONRPC.Error{} = error} -> {client, [error], []}
      {:error, :invalid_response} -> {client, [], []}
    end
  end

  defp check_setup(%{phase: :initializing}, _params), do: {:error, :not_initialized}

  defp check_setup(%{phase: :initialized, capabilities: capabilities}, params) do
    cond do
      not match?(%{session: %{}}, capabilities) ->
        {:error, {:unsupported, :session}}

      params.mcp_servers != [] and not match?(%{session: %{mcp: %{acp: %{}}}}, capabilities) ->
        {:error, {:unsupported, :mcp_over_acp}}

      params.system_prompt != nil and not match?(%{session: %{system_prompt: %{}}}, capabilities) ->
        {:error, {:unsupported, :system_prompt}}

      true ->
        :ok
    end
  end

  defp check_setup(_client, _params), do: {:error, :session_exists}

  defp open_session(client, params),
    do: %{
      client
      | phase: :opening_session,
        mcp_server_ids: Enum.map(params.mcp_servers, & &1.server_id)
    }

  defp find_option(options, config_id) do
    case Enum.find(options, &(&1.config_id == config_id)) do
      nil -> {:error, {:unknown_option, Enum.map(options, & &1.config_id)}}
      option -> {:ok, option}
    end
  end

  defp check_value(%{current_value: value}, value), do: :already_set

  defp check_value(option, value) do
    values = ConfigOption.values(option)
    if value in values, do: :ok, else: {:error, {:not_offered, values}}
  end

  defp mcp_response({:result, result}), do: %McpResponse{result: result}

  defp mcp_response({:error, code, message}),
    do: %McpResponse{error: %Error{code: code, message: message}}

  defp permission_outcome(:cancelled), do: %PermissionOutcome{outcome: "cancelled"}

  defp permission_outcome({:selected, option_id}),
    do: %PermissionOutcome{outcome: "selected", option_id: option_id}
end
