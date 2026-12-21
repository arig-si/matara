defmodule MataraWeb.ScriptedAgent do
  @moduledoc false
  use GenServer

  alias MataraWeb.ScriptedWorkbenchProvider

  defstruct [
    :test,
    :provider,
    :workbench_id,
    :seq,
    tool_calls: [],
    capabilities: %{},
    pending: nil,
    cost: nil,
    between: nil
  ]

  def start_link(test, opts \\ []), do: GenServer.start_link(__MODULE__, {test, opts})

  def attach(agent, provider), do: GenServer.call(agent, {:attach, provider})
  def reset(agent), do: GenServer.call(agent, :reset)

  @impl true
  def init({test, opts}) do
    {:ok,
     %__MODULE__{
       test: test,
       seq: 0,
       tool_calls: Keyword.get(opts, :tool_calls, []),
       cost: opts[:cost],
       between: opts[:between],
       capabilities: Keyword.get(opts, :capabilities, %{"mcpCapabilities" => %{"acp" => true}})
     }}
  end

  @impl true
  def handle_call({:attach, provider}, _from, state),
    do: {:reply, :ok, %{state | provider: provider}}

  def handle_call(:reset, _from, state), do: {:reply, :ok, %{state | seq: 0, pending: nil}}

  @impl true
  def handle_info(
        {:from_matara, "agent/message", %{"message" => message, "workbenchId" => id}} = event,
        state
      ) do
    send(state.test, event)
    {:noreply, handle_acp(JSON.decode!(message), %{state | workbench_id: id})}
  end

  def handle_info({:from_matara, "workbench/create", %{"workbenchId" => id}} = event, state) do
    send(state.test, event)
    {:noreply, %{state | workbench_id: id}}
  end

  def handle_info({:from_matara, _method, _params} = event, state) do
    send(state.test, event)
    {:noreply, state}
  end

  def handle_info(other, state) do
    send(state.test, other)
    {:noreply, state}
  end

  defp handle_acp(%{"method" => "initialize", "id" => id}, state),
    do: reply(state, id, %{protocolVersion: 1, agentCapabilities: state.capabilities})

  defp handle_acp(%{"method" => "session/new", "id" => id} = message, state) do
    send(state.test, {:session_new, message["params"]})
    reply(state, id, %{sessionId: "s1", configOptions: model_options()})
  end

  defp handle_acp(
         %{"method" => "session/set_config_option", "id" => id, "params" => params},
         state
       ) do
    send(state.test, {:config_option, params})
    reply(state, id, %{configOptions: model_options(params["value"])})
  end

  defp handle_acp(%{"method" => "session/prompt", "id" => id, "params" => params}, state) do
    send(state.test, {:prompt, params["prompt"]})
    state = %{state | pending: id}
    state = if state.cost, do: usage(state), else: state
    next_tool_call(state)
  end

  defp handle_acp(%{"id" => "tool-" <> _, "result" => result}, state) do
    send(state.test, {:tool_result, result})
    if state.between, do: state.between.()
    next_tool_call(state)
  end

  defp handle_acp(_message, state), do: state

  defp next_tool_call(%{tool_calls: [{name, arguments} | rest]} = state) do
    request = %{
      jsonrpc: "2.0",
      id: "tool-#{length(rest)}",
      method: "mcp/message",
      params: %{
        serverId: "matara",
        method: "tools/call",
        params: %{name: name, arguments: arguments}
      }
    }

    send_client(%{state | tool_calls: rest}, request)
  end

  defp next_tool_call(%{pending: id} = state),
    do: reply(%{state | pending: nil}, id, %{stopReason: "end_turn"})

  defp usage(state) do
    send_client(state, %{
      jsonrpc: "2.0",
      method: "session/update",
      params: %{
        sessionId: "s1",
        update: %{sessionUpdate: "usage_update", cost: state.cost}
      }
    })
  end

  defp model_options(current \\ "default") do
    [
      %{
        "id" => "model",
        "category" => "model",
        "type" => "select",
        "currentValue" => current,
        "options" => [
          %{"value" => "default", "name" => "default"},
          %{"value" => "m", "name" => "m"}
        ]
      }
    ]
  end

  defp reply(state, id, result), do: send_client(state, %{jsonrpc: "2.0", id: id, result: result})

  defp send_client(state, message) do
    seq = state.seq + 1

    ScriptedWorkbenchProvider.notify(state.provider, "client/message", %{
      "workbenchId" => state.workbench_id,
      "seq" => seq,
      "message" => JSON.encode!(message)
    })

    %{state | seq: seq}
  end
end
