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
    between: nil,
    permission: false,
    resume_options: true,
    exited: nil,
    received: 0,
    history: [],
    hold: false,
    held: nil
  ]

  def start_link(test, opts \\ []), do: GenServer.start_link(__MODULE__, {test, opts})

  def attach(agent, provider), do: GenServer.call(agent, {:attach, provider})
  def reset(agent), do: GenServer.call(agent, :reset)
  def received(agent), do: GenServer.call(agent, :received)
  def exit(agent, code), do: GenServer.call(agent, {:exit, code})
  def release(agent, mode \\ :ok), do: GenServer.call(agent, {:release, mode})
  def set_cost(agent, cost), do: GenServer.call(agent, {:set_cost, cost})

  def attach_reply(agent, last_received),
    do: GenServer.call(agent, {:attach_reply, last_received})

  @impl true
  def init({test, opts}) do
    Process.put(:"$callers", [test])

    {:ok,
     %__MODULE__{
       test: test,
       seq: 0,
       tool_calls: Keyword.get(opts, :tool_calls, []),
       cost: opts[:cost],
       between: opts[:between],
       hold: Keyword.get(opts, :hold, false),
       permission: Keyword.get(opts, :permission, false),
       resume_options: Keyword.get(opts, :resume_options, true),
       capabilities: Keyword.get(opts, :capabilities, %{"mcpCapabilities" => %{"acp" => true}})
     }}
  end

  @impl true
  def handle_call({:attach, provider}, _from, state),
    do: {:reply, :ok, %{state | provider: provider}}

  def handle_call(:reset, _from, state),
    do: {:reply, :ok, %{state | seq: 0, pending: nil, received: 0, history: [], held: nil}}

  def handle_call(:received, _from, state), do: {:reply, state.received, state}

  def handle_call({:release, _mode}, _from, %{held: nil} = state), do: {:reply, :ok, state}

  def handle_call({:release, :ok}, _from, %{held: id} = state),
    do: {:reply, :ok, reply(%{state | held: nil}, id, %{stopReason: "end_turn"})}

  def handle_call({:release, :error}, _from, %{held: id} = state) do
    message = %{jsonrpc: "2.0", id: id, error: %{code: -32_000, message: "boom"}}
    {:reply, :ok, send_client(%{state | held: nil}, message)}
  end

  def handle_call({:set_cost, cost}, _from, state), do: {:reply, :ok, %{state | cost: cost}}

  def handle_call({:exit, code}, _from, state) do
    notify_exit(state, code)
    {:reply, :ok, %{state | exited: code}}
  end

  def handle_call({:attach_reply, last_received}, _from, state) do
    Process.send_after(self(), {:replay, last_received}, 30)
    {:reply, state.received, state}
  end

  @impl true
  def handle_info(
        {:from_matara, "agent/message", %{"message" => message, "workbenchId" => id}} = event,
        state
      ) do
    send(state.test, event)
    seq = event |> elem(2) |> Map.fetch!("seq") |> then(&{:ok, &1}) |> elem(1)
    state = %{state | workbench_id: id}

    if seq == state.received + 1 do
      Process.send_after(self(), :ack, 50)
      {:noreply, handle_acp(JSON.decode!(message), %{state | received: seq})}
    else
      {:noreply, state}
    end
  end

  def handle_info(:ack, state) do
    ScriptedWorkbenchProvider.notify(state.provider, "messages/ack", %{
      "workbenchId" => state.workbench_id,
      "lastReceived" => state.received
    })

    {:noreply, state}
  catch
    :exit, _provider_gone -> {:noreply, state}
  end

  def handle_info({:from_matara, "workbench/create", %{"workbenchId" => id}} = event, state) do
    send(state.test, event)
    {:noreply, %{state | workbench_id: id}}
  end

  def handle_info({:replay, last_received}, state) do
    if state.exited, do: notify_exit(state, state.exited)

    for {seq, message} <- Enum.reverse(state.history), seq > last_received do
      notify(state, seq, message)
    end

    {:noreply, state}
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

    reply(
      state,
      id,
      if(state.resume_options, do: %{configOptions: model_options(params["value"])}, else: %{})
    )
  end

  defp handle_acp(%{"method" => "session/resume", "id" => id} = message, state) do
    send(state.test, {:session_resume, message["params"]})
    reply(state, id, if(state.resume_options, do: %{configOptions: model_options()}, else: %{}))
  end

  defp handle_acp(%{"method" => "session/prompt", "id" => id, "params" => params}, state) do
    send(state.test, {:prompt, params["prompt"]})
    state = %{state | pending: id}
    state = if state.cost, do: usage(state), else: state

    cond do
      state.permission -> ask_permission(state)
      state.hold -> %{state | held: id, pending: nil}
      true -> next_tool_call(state)
    end
  end

  defp handle_acp(%{"id" => "perm-1", "result" => result}, state) do
    send(state.test, {:permission_answer, result})
    next_tool_call(%{state | permission: false})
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

  defp ask_permission(state) do
    send_client(state, %{
      jsonrpc: "2.0",
      id: "perm-1",
      method: "session/request_permission",
      params: %{
        sessionId: "s1",
        options: [
          %{optionId: "no", name: "Reject", kind: "reject_once"},
          %{optionId: "yes", name: "Allow", kind: "allow_once"}
        ]
      }
    })
  end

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

    line = JSON.encode!(message)

    notify(state, seq, line)

    %{state | seq: seq, history: [{seq, line} | state.history]}
  end

  defp notify_exit(state, code) do
    ScriptedWorkbenchProvider.notify(state.provider, "agent/exited", %{
      "workbenchId" => state.workbench_id,
      "exitCode" => code
    })
  catch
    :exit, _provider_gone -> :ok
  end

  defp notify(state, seq, message) do
    ScriptedWorkbenchProvider.notify(state.provider, "client/message", %{
      "workbenchId" => state.workbench_id,
      "seq" => seq,
      "message" => message
    })
  catch
    :exit, _provider_gone -> :ok
  end
end
