defmodule MataraWeb.WorkbenchProviderApi.V1.Socket do
  @moduledoc false
  @behaviour WebSock

  alias JSONRPC.Error
  alias JSONRPC.Request
  alias JSONRPC.Result
  alias Matara.WorkbenchProviders

  @protocol_version 1
  @initialize_timeout_ms Application.compile_env(
                           :matara,
                           :workbench_provider_initialize_timeout_ms,
                           5_000
                         )

  @protocol_error 1002
  @unsupported_data 1003
  @initialize_timeout 4000
  @unsupported_protocol_version 4001
  @replaced 4002
  @unauthorized 4003

  defstruct [:workbench_provider_id, :token_id, initialized?: false]

  @impl true
  def init(%__MODULE__{} = state) do
    :ok = WorkbenchProviders.subscribe_to_token_revocation(state.token_id)
    Process.send_after(self(), :initialize_timeout, @initialize_timeout_ms)
    {:ok, state}
  end

  @impl true
  def handle_in({text, [opcode: :text]}, state) do
    with {:ok, decoded} <- JSONRPC.decode(text),
         {:ok, message} <- JSONRPC.parse(decoded) do
      handle_message(message, state)
    else
      {:error, %Error{} = error} -> reply(error, state)
      {:error, :invalid_response} -> close(@protocol_error, state)
    end
  end

  def handle_in({_data, [opcode: :binary]}, state), do: close(@unsupported_data, state)

  @impl true
  def handle_info(:initialize_timeout, %{initialized?: false} = state),
    do: close(@initialize_timeout, state)

  def handle_info(:connection_replaced, state), do: close(@replaced, state)

  def handle_info(message, state) when message in [:token_revoked, :workbench_provider_deleted],
    do: close(@unauthorized, state)

  def handle_info(_message, state), do: {:ok, state}

  @impl true
  def terminate(_reason, state),
    do: WorkbenchProviders.disconnect_workbench_provider(state.workbench_provider_id)

  defp handle_message(%Request{method: "initialize"} = request, %{initialized?: false} = state),
    do: initialize(request, state)

  defp handle_message(%Request{method: "initialize", id: id}, state),
    do: reply(Error.new(id, :invalid_request), state)

  defp handle_message(%Request{id: id}, state), do: reply(Error.new(id, :method_not_found), state)

  defp handle_message(_message, state), do: {:ok, state}

  defp initialize(%Request{id: id, params: %{"protocolVersion" => @protocol_version}}, state) do
    case WorkbenchProviders.connect_workbench_provider(
           state.workbench_provider_id,
           state.token_id
         ) do
      {:ok, provider} ->
        result = %{
          protocolVersion: @protocol_version,
          workbenchProvider: %{id: to_string(provider.id), name: provider.name}
        }

        reply(%Result{id: id, result: result}, %{state | initialized?: true})

      {:error, :unauthenticated} ->
        close(@unauthorized, state)
    end
  end

  defp initialize(%Request{id: id, params: %{"protocolVersion" => version}}, state)
       when is_integer(version) do
    error = %Error{
      id: id,
      code: -32_000,
      message: "Unsupported protocol version",
      data: %{supported: [@protocol_version]}
    }

    {:stop, :normal, @unsupported_protocol_version, frame(error), state}
  end

  defp initialize(%Request{id: id}, state), do: reply(Error.new(id, :invalid_params), state)

  defp reply(message, state), do: {:push, frame(message), state}
  defp frame(message), do: {:text, JSONRPC.encode(message)}
  defp close(code, state), do: {:stop, :normal, code, state}
end
