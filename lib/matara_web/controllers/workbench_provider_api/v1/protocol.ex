defmodule MataraWeb.WorkbenchProviderApi.V1.Protocol do
  @moduledoc false

  alias Matara.WorkbenchProviders.Offer
  alias Matara.WorkbenchProviders.Workbench

  @states %{"creating" => :creating, "ready" => :ready, "failed" => :failed}

  def request(:list_offers), do: {"offers/list", %{}}
  def request(:list_workbenches), do: {"workbench/list", %{}}

  def request({:create_workbench, workbench_id, offer}),
    do: {"workbench/create", %{workbenchId: workbench_id, offer: offer}}

  def request({:destroy_workbench, workbench_id}),
    do: {"workbench/destroy", %{workbenchId: workbench_id}}

  def request({:start_agent, workbench_id, harness}),
    do: {"agent/start", %{workbenchId: workbench_id, harness: harness}}

  def request({:attach_agent, workbench_id, last_received}),
    do: {"agent/attach", %{workbenchId: workbench_id, lastReceived: last_received}}

  def agent_message(workbench_id, seq, message),
    do: {"agent/message", %{workbenchId: workbench_id, seq: seq, message: message}}

  def result(:list_offers, %{"offers" => offers}) when is_list(offers), do: all(offers, &offer/1)

  def result(:list_workbenches, %{"workbenches" => workbenches}) when is_list(workbenches),
    do: all(workbenches, &workbench/1)

  def result({:attach_agent, _, _}, %{"lastReceived" => last_received})
      when is_integer(last_received) and last_received >= 0, do: {:ok, last_received}

  def result({:attach_agent, _, _}, _), do: :error
  def result(command, %{}) when is_tuple(command), do: :ok
  def result(_command, _result), do: :error

  def notification("workbench/changed", %{"workbench" => workbench}) do
    case workbench(workbench) do
      {:ok, workbench} -> {:ok, {:workbench_changed, workbench}}
      :error -> :ignore
    end
  end

  def notification("client/message", %{
        "workbenchId" => workbench_id,
        "seq" => seq,
        "message" => message
      })
      when is_binary(workbench_id) and is_integer(seq) and seq > 0 and is_binary(message),
      do: {:ok, {:client_message, workbench_id, seq, message}}

  def notification("agent/exited", %{"workbenchId" => workbench_id} = params)
      when is_binary(workbench_id) do
    case Map.get(params, "exitCode") do
      code when is_nil(code) or is_integer(code) -> {:ok, {:agent_exited, workbench_id, code}}
      _ -> :ignore
    end
  end

  def notification(_method, _params), do: :ignore

  defp offer(%{"name" => name, "labels" => labels, "capacity" => capacity})
       when is_binary(name) and is_map(labels) and is_integer(capacity) and capacity >= 0 do
    if Enum.all?(labels, fn {key, value} -> is_binary(key) and is_binary(value) end),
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
    case Map.get(workbench, "message") do
      message when is_nil(message) or is_binary(message) ->
        {:ok,
         %Workbench{
           id: id,
           offer: offer,
           state: Map.fetch!(@states, state),
           reference: reference,
           message: message
         }}

      _ ->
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
end
