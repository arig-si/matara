defmodule MataraWeb.WorkbenchProviderApi.V1.Socket do
  @moduledoc false
  @behaviour WebSock

  alias JSONRPC.Error
  alias JSONRPC.Notification
  alias JSONRPC.Request
  alias JSONRPC.Result
  alias Matara.WorkbenchProviders
  alias MataraWeb.WorkbenchProviderApi.V1.Protocol

  require Logger

  @protocol_version 1
  @initialize_timeout_ms Application.compile_env(
                           :matara,
                           :workbench_provider_initialize_timeout_ms,
                           5_000
                         )

  @call_timeout_ms 15_000
  @abandon_ms to_timeout(minute: 10)
  @offers_retry_ms Application.compile_env(
                     :matara,
                     [WorkbenchProviders, :offers_retry],
                     5_000
                   )

  @protocol_error 1002
  @unsupported_data 1003
  @initialize_timeout 4000
  @unsupported_protocol_version 4001
  @replaced 4002
  @unauthorized 4003

  defstruct [
    :workbench_provider,
    :token_id,
    offers_request: nil,
    offers_again?: false,
    initialized?: false,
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

  def handle_info({:provider_call, from, command}, state) when is_reference(from) do
    case build_request(command, from, state) do
      {:ok, frame, state} ->
        Process.send_after(self(), {:call_timeout, state.next_id - 1}, abandon_ms(command))
        send(from, {from, :accepted})
        {:push, frame, state}

      :error ->
        send(from, {from, {:rejected, :invalid_request}})
        {:ok, state}
    end
  end

  def handle_info({:provider_notify, {:agent_message, workbench_id, seq, message}}, state) do
    case Protocol.agent_message(workbench_id, seq, message) do
      {:ok, {method, params}} ->
        reply(%Notification{method: method, params: params}, state)

      :error ->
        Logger.warning("Dropped an agent/message that does not fit the protocol")
        {:ok, state}
    end
  end

  def handle_info({:provider_notify, {:messages_ack, workbench_id, last_received}}, state) do
    case Protocol.messages_ack(workbench_id, last_received) do
      {:ok, {method, params}} ->
        reply(%Notification{method: method, params: params}, state)

      :error ->
        Logger.warning("Dropped a messages/ack that does not fit the protocol")
        {:ok, state}
    end
  end

  def handle_info({:call_timeout, id}, state) do
    {entry, pending} = Map.pop(state.pending, id)
    state = %{state | pending: pending}

    case entry do
      nil ->
        {:ok, state}

      {:offers, _} ->
        state |> offers_failed("timed out") |> push()

      {_from, _command} ->
        {:ok, state}
    end
  end

  def handle_info(:retry_offers, state), do: state |> request_offers() |> push()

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
    do: state |> request_offers() |> push()

  defp handle_message(%Notification{} = notification, %{initialized?: true} = state) do
    case Protocol.notification(notification.method, notification.params) do
      {:ok, event} ->
        WorkbenchProviders.publish_workbench_provider_event(state.workbench_provider.id, event)

      {:error, :malformed} ->
        Logger.warning(
          "Dropped a malformed #{notification.method} notification from Workbench Provider #{state.workbench_provider.id}"
        )

      :ignore ->
        :ok
    end

    {:ok, state}
  end

  defp handle_message(%type{id: id} = message, state) when type in [Result, Error] do
    {entry, pending} = Map.pop(state.pending, id)
    state |> Map.put(:pending, pending) |> settle(entry, message) |> push()
  end

  defp handle_message(_message, state), do: {:ok, state}

  defp push({[], state}), do: {:ok, state}
  defp push({frames, state}), do: {:push, frames, state}

  defp abandon_ms({:exec_workbench, _workbench_id, %{timeout_ms: timeout_ms}}),
    do: timeout_ms + @abandon_ms

  defp abandon_ms(_command), do: @abandon_ms

  defp build_request(command, from, state) do
    with {:ok, {method, params}} <- Protocol.request(command) do
      id = state.next_id
      state = %{state | next_id: id + 1, pending: Map.put(state.pending, id, {from, command})}
      {:ok, frame(%Request{id: id, method: method, params: params}), state}
    end
  end

  defp request_offers(%{offers_request: nil} = state) do
    {:ok, frame, state} = build_request(:list_offers, :offers, state)
    id = state.next_id - 1
    Process.send_after(self(), {:call_timeout, id}, @call_timeout_ms)
    {[frame], %{state | offers_request: id}}
  end

  defp request_offers(state), do: {[], %{state | offers_again?: true}}

  defp settle(state, nil, _message), do: {[], state}

  defp settle(state, {:offers, :list_offers}, %Result{result: result}) do
    case Protocol.result(:list_offers, result) do
      {:ok, offers} -> offers_received(state, offers)
      :error -> offers_failed(state, "malformed answer")
    end
  end

  defp settle(state, {:offers, _}, %Error{code: code}), do: offers_failed(state, "error #{code}")

  defp settle(state, {from, command}, %Result{result: result}) do
    answer(from, call_result(command, result))
    {[], state}
  end

  defp settle(state, {from, _command}, %Error{} = error) do
    answer(from, {:error, Protocol.provider_error(error.code, error.message, error.data)})
    {[], state}
  end

  defp offers_received(state, offers) do
    id = state.workbench_provider.id
    WorkbenchProviders.store_offers(id, offers)
    WorkbenchProviders.publish_workbench_provider_event(id, {:offers, offers})
    offers_settled(state)
  end

  defp offers_failed(state, reason) do
    Logger.warning(
      "Could not read the offers of Workbench Provider #{state.workbench_provider.id}: #{reason}"
    )

    if not state.offers_again?, do: Process.send_after(self(), :retry_offers, @offers_retry_ms)
    offers_settled(state)
  end

  defp offers_settled(%{offers_again?: true} = state),
    do: request_offers(%{state | offers_request: nil, offers_again?: false})

  defp offers_settled(state), do: {[], %{state | offers_request: nil}}

  defp call_result(command, result) do
    case Protocol.result(command, result) do
      :error -> {:error, :invalid_response}
      other -> other
    end
  end

  defp answer(from, reply), do: send(from, {from, reply})

  defp initialize(%Request{id: id, params: %{"protocolVersion" => @protocol_version}}, state) do
    provider = state.workbench_provider
    :ok = WorkbenchProviders.connect_workbench_provider(provider.id)

    result = %{
      protocolVersion: @protocol_version,
      workbenchProvider: %{id: to_string(provider.id), name: provider.name}
    }

    {frames, state} = request_offers(%{state | initialized?: true})
    {:push, [frame(%Result{id: id, result: result}) | frames], state}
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
