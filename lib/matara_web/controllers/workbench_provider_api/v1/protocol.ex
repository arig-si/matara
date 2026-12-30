defmodule MataraWeb.WorkbenchProviderApi.V1.Protocol do
  @moduledoc false

  alias Matara.Access.AccessToken
  alias Matara.WorkbenchProviders.Command
  alias Matara.WorkbenchProviders.CommandResult
  alias Matara.WorkbenchProviders.FileRead
  alias Matara.WorkbenchProviders.FileWrite
  alias Matara.WorkbenchProviders.Offer
  alias Matara.WorkbenchProviders.ProviderError
  alias Matara.WorkbenchProviders.Workbench

  @states %{"creating" => :creating, "ready" => :ready, "failed" => :failed}

  @max_offers 100
  @max_labels 50
  @max_workbenches 1_000
  @max_name_bytes 256
  @max_reference_bytes 1_000
  @max_message_chars 4_000
  @max_error_message_chars 1_000
  @max_error_data_bytes 4_096

  def request(:list_offers), do: {:ok, {"offers/list", %{}}}
  def request(:list_workbenches), do: {:ok, {"workbench/list", %{}}}

  def request({:create_workbench, workbench_id, offer, %AccessToken{token: token}}) do
    if text?(workbench_id) and text?(offer),
      do:
        {:ok,
         {"workbench/create", %{workbenchId: workbench_id, offer: offer, accessToken: token}}},
      else: :error
  end

  def request({:destroy_workbench, workbench_id}) do
    if text?(workbench_id),
      do: {:ok, {"workbench/destroy", %{workbenchId: workbench_id}}},
      else: :error
  end

  def request({:exec_workbench, workbench_id, %Command{} = command}) do
    if text?(workbench_id) do
      params = %{
        workbenchId: workbench_id,
        command: command.command,
        env: command.env,
        timeoutMs: command.timeout_ms
      }

      params = if command.stdin, do: Map.put(params, :stdin, command.stdin), else: params
      {:ok, {"workbench/exec", params}}
    else
      :error
    end
  end

  def request({:write_file, workbench_id, %FileWrite{} = file_write}) do
    if text?(workbench_id) do
      params = %{
        workbenchId: workbench_id,
        path: file_write.path,
        from: file_write.from,
        timeoutMs: file_write.timeout_ms
      }

      {:ok, {"file/write", params}}
    else
      :error
    end
  end

  def request({:read_file, workbench_id, %FileRead{} = file_read}) do
    if text?(workbench_id) do
      params = %{
        workbenchId: workbench_id,
        path: file_read.path,
        to: file_read.to,
        timeoutMs: file_read.timeout_ms
      }

      {:ok, {"file/read", params}}
    else
      :error
    end
  end

  def request({:start_agent, workbench_id, harness, inference}) do
    if text?(workbench_id) and text?(harness) do
      params = %{workbenchId: workbench_id, harness: harness}

      params =
        if inference, do: Map.put(params, :inference, Map.from_struct(inference)), else: params

      {:ok, {"agent/start", params}}
    else
      :error
    end
  end

  def request({:stop_agent, workbench_id}) do
    if text?(workbench_id),
      do: {:ok, {"agent/stop", %{workbenchId: workbench_id}}},
      else: :error
  end

  def request({:attach_agent, workbench_id, last_received}) do
    if text?(workbench_id) and is_integer(last_received) and last_received >= 0,
      do: {:ok, {"agent/attach", %{workbenchId: workbench_id, lastReceived: last_received}}},
      else: :error
  end

  def request(_command), do: :error

  def agent_message(workbench_id, seq, message) do
    if text?(workbench_id) and is_integer(seq) and seq > 0 and text?(message),
      do: {:ok, {"agent/message", %{workbenchId: workbench_id, seq: seq, message: message}}},
      else: :error
  end

  def messages_ack(workbench_id, last_received) do
    if text?(workbench_id) and is_integer(last_received) and last_received >= 0,
      do: {:ok, {"messages/ack", %{workbenchId: workbench_id, lastReceived: last_received}}},
      else: :error
  end

  def result(:list_offers, %{"offers" => offers}) when is_list(offers) do
    if length(offers) <= @max_offers, do: all(offers, &offer/1), else: :error
  end

  def result(:list_workbenches, %{"workbenches" => workbenches}) when is_list(workbenches) do
    if length(workbenches) <= @max_workbenches, do: all(workbenches, &workbench/1), else: :error
  end

  def result({:attach_agent, _, _}, %{"lastReceived" => last_received})
      when is_integer(last_received) and last_received >= 0, do: {:ok, last_received}

  def result({:attach_agent, _, _}, _), do: :error

  def result({:exec_workbench, _, _}, %{
        "exitCode" => exit_code,
        "stdout" => stdout,
        "stderr" => stderr,
        "truncated" => truncated
      })
      when is_integer(exit_code) and is_binary(stdout) and is_binary(stderr) and
             is_boolean(truncated),
      do:
        {:ok,
         %CommandResult{
           exit_code: exit_code,
           stdout: stdout,
           stderr: stderr,
           truncated: truncated
         }}

  def result({:exec_workbench, _, _}, _), do: :error

  def result({:read_file, _, _}, %{"bytes" => bytes}) when is_integer(bytes) and bytes >= 0,
    do: {:ok, bytes}

  def result({:read_file, _, _}, _), do: :error
  def result(command, %{}) when is_tuple(command), do: :ok
  def result(_command, _result), do: :error

  def provider_error(code, message, data) do
    %ProviderError{
      reason: error_reason(code),
      code: code,
      message: if(is_binary(message), do: truncate(message, @max_error_message_chars)),
      data: bounded_data(data)
    }
  end

  defp error_reason(-32_003), do: :unsupported_harness
  defp error_reason(-32_004), do: :unknown_workbench
  defp error_reason(-32_005), do: :unknown_agent
  defp error_reason(-32_006), do: :messages_gone
  defp error_reason(-32_007), do: :command_timed_out
  defp error_reason(-32_008), do: :transfer_failed
  defp error_reason(-32_602), do: :invalid_request
  defp error_reason(_code), do: :other

  def notification("workbench/changed", %{"workbench" => workbench}) do
    case workbench(workbench) do
      {:ok, workbench} -> {:ok, {:workbench_changed, workbench}}
      :error -> {:error, :malformed}
    end
  end

  def notification("workbench/changed", _params), do: {:error, :malformed}

  def notification("client/message", %{
        "workbenchId" => workbench_id,
        "seq" => seq,
        "message" => message
      })
      when is_binary(workbench_id) and is_integer(seq) and seq > 0 and is_binary(message),
      do: {:ok, {:client_message, workbench_id, seq, message}}

  def notification("client/message", _params), do: {:error, :malformed}

  def notification("messages/ack", %{"workbenchId" => workbench_id, "lastReceived" => last})
      when is_binary(workbench_id) and is_integer(last) and last >= 0,
      do: {:ok, {:messages_ack, workbench_id, last}}

  def notification("messages/ack", _params), do: {:error, :malformed}

  def notification("agent/exited", %{"workbenchId" => workbench_id} = params)
      when is_binary(workbench_id) do
    case Map.get(params, "exitCode") do
      code when is_integer(code) -> {:ok, {:agent_exited, workbench_id, code}}
      _ -> {:ok, {:agent_exited, workbench_id, nil}}
    end
  end

  def notification("agent/exited", _params), do: {:error, :malformed}
  def notification(_method, _params), do: :ignore

  defp offer(%{"name" => name, "labels" => labels, "capacity" => capacity})
       when is_binary(name) and is_map(labels) and is_integer(capacity) and capacity >= 0 do
    if short?(name) and map_size(labels) <= @max_labels and
         Enum.all?(labels, fn {key, value} -> short?(key) and short?(value) end),
       do: {:ok, %Offer{name: name, labels: labels, capacity: capacity}},
       else: :error
  end

  defp offer(_), do: :error

  defp workbench(
         %{"workbenchId" => id, "offer" => offer, "state" => state, "reference" => reference} =
           workbench
       )
       when is_binary(id) and is_binary(offer) and is_map_key(@states, state) and
              is_binary(reference) do
    message = Map.get(workbench, "message")

    if short?(id) and short?(offer) and byte_size(reference) <= @max_reference_bytes and
         (is_nil(message) or is_binary(message)) do
      {:ok,
       %Workbench{
         id: id,
         offer: offer,
         state: Map.fetch!(@states, state),
         reference: reference,
         message: message && truncate(message, @max_message_chars)
       }}
    else
      :error
    end
  end

  defp workbench(_), do: :error

  defp all(items, parse) do
    items
    |> Enum.reduce_while({:ok, []}, fn item, {:ok, acc} ->
      case parse.(item) do
        {:ok, parsed} -> {:cont, {:ok, [parsed | acc]}}
        :error -> {:halt, :error}
      end
    end)
    |> case do
      {:ok, parsed} -> {:ok, Enum.reverse(parsed)}
      :error -> :error
    end
  end

  defp text?(value), do: is_binary(value) and String.valid?(value)
  defp short?(value), do: is_binary(value) and byte_size(value) <= @max_name_bytes

  defp truncate(text, chars), do: String.slice(text, 0, chars)

  defp bounded_data(nil), do: nil

  defp bounded_data(data) do
    if byte_size(JSON.encode!(data)) <= @max_error_data_bytes, do: data
  end
end
