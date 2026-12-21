defmodule MataraWeb.WorkbenchProviderApi.V1.Socket do
  @moduledoc false
  @behaviour WebSock

  alias JSONRPC.Error
  alias JSONRPC.Notification
  alias JSONRPC.Request
  alias JSONRPC.Result
  alias Matara.WorkbenchProviders
  alias Matara.WorkbenchProviders.ProviderError
  alias MataraWeb.WorkbenchProviderApi.V1.Protocol

  @protocol_version 1
  @initialize_timeout_ms Application.compile_env(
                           :matara,
                           :workbench_provider_initialize_timeout_ms,
                           5_000
                         )

  @call_timeout_ms 15_000

  @protocol_error 1002
  @unsupported_data 1003
  @initialize_timeout 4000
  @unsupported_protocol_version 4001
  @replaced 4002
  @unauthorized 4003

  defstruct [
    :workbench_provider,
    :token_id,
    :offers_request,
    initialized?: false,
    offers: [],
    next_id: 1,
    pending: %{}
  ]

  @impl true
  def init(%__MODULE__{} = state) do
    :ok = WorkbenchProviders.subscribe_to_token_revocation(state.token_id)
    :ok = WorkbenchProviders.subscribe_to_workbench_provider_deletion(state.workbench_provider.id)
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

  def handle_info({:provider_call, {pid, ref} = from, command, timeout}, state)
      when is_pid(pid) and is_reference(ref), do: push_request(command, from, timeout, state)

  def handle_info({:provider_offers, {pid, ref}}, state) do
    send(pid, {ref, {:ok, state.offers}})
    {:ok, state}
  end

  def handle_info({:provider_notify, {:agent_message, workbench_id, seq, message}}, state) do
    {method, params} = Protocol.agent_message(workbench_id, seq, message)
    reply(%Notification{method: method, params: params}, state)
  end

  def handle_info({:call_timeout, id}, state) do
    {entry, pending} = Map.pop(state.pending, id)
    answer(entry, {:error, :timeout})
    {:ok, %{state | pending: pending}}
  end

  def handle_info(_message, state), do: {:ok, state}

  @impl true
  def terminate(_reason, state),
    do: WorkbenchProviders.disconnect_workbench_provider(state.workbench_provider.id)

  defp handle_message(%Request{method: "initialize"} = request, %{initialized?: false} = state),
    do: initialize(request, state)

  defp handle_message(%Request{method: "initialize", id: id}, state),
    do: reply(Error.new(id, :invalid_request), state)

  defp handle_message(%Request{id: id}, state), do: reply(Error.new(id, :method_not_found), state)

  defp handle_message(%Notification{method: "offers/changed"}, %{initialized?: true} = state),
    do: push_request(:list_offers, :offers, @call_timeout_ms, state)

  defp handle_message(%Notification{} = notification, %{initialized?: true} = state) do
    with {:ok, event} <- Protocol.notification(notification.method, notification.params) do
      WorkbenchProviders.publish_workbench_provider_event(state.workbench_provider.id, event)
    end

    {:ok, state}
  end

  defp handle_message(%type{id: id} = message, state) when type in [Result, Error] do
    {entry, pending} = Map.pop(state.pending, id)
    {:ok, settle(entry, id, message, %{state | pending: pending})}
  end

  defp handle_message(_message, state), do: {:ok, state}

  defp push_request(command, from, timeout, state) do
    {request_frame, state} = build_request(command, from, timeout, state)
    {:push, request_frame, state}
  end

  defp build_request(command, from, timeout, state) do
    id = state.next_id
    {method, params} = Protocol.request(command)
    Process.send_after(self(), {:call_timeout, id}, timeout)

    state = %{
      state
      | next_id: id + 1,
        pending: Map.put(state.pending, id, {from, command}),
        offers_request: if(from == :offers, do: id, else: state.offers_request)
    }

    {frame(%Request{id: id, method: method, params: params}), state}
  end

  defp settle(nil, _id, _message, state), do: state

  defp settle({:offers, :list_offers}, id, %Result{result: result}, %{offers_request: id} = state) do
    case Protocol.result(:list_offers, result) do
      {:ok, offers} ->
        WorkbenchProviders.publish_workbench_provider_event(
          state.workbench_provider.id,
          {:offers, offers}
        )

        %{state | offers: offers}

      :error ->
        state
    end
  end

  defp settle({:offers, _}, _id, _message, state), do: state

  defp settle({from, command}, _id, %Result{result: result}, state) do
    answer({from, command}, call_result(command, result))
    state
  end

  defp settle({from, command}, _id, %Error{} = error, state) do
    provider_error = %ProviderError{code: error.code, message: error.message, data: error.data}
    answer({from, command}, {:error, provider_error})
    state
  end

  defp call_result(command, result) do
    case Protocol.result(command, result) do
      :error -> {:error, :invalid_response}
      other -> other
    end
  end

  defp answer({{pid, ref}, _command}, reply), do: send(pid, {ref, reply})
  defp answer(_entry, _reply), do: :ok

  defp initialize(%Request{id: id, params: %{"protocolVersion" => @protocol_version}}, state) do
    provider = state.workbench_provider
    :ok = WorkbenchProviders.connect_workbench_provider(provider.id)

    result = %{
      protocolVersion: @protocol_version,
      workbenchProvider: %{id: to_string(provider.id), name: provider.name}
    }

    {offers_request, state} =
      build_request(:list_offers, :offers, @call_timeout_ms, %{state | initialized?: true})

    {:push, [frame(%Result{id: id, result: result}), offers_request], state}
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
