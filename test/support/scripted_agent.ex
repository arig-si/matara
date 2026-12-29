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
    says: [],
    refuses_resume: false,
    capabilities: %{},
    cost: nil,
    between: nil,
    permission: false,
    exited: nil,
    received: 0,
    history: [],
    hold: false,
    held: false
  ]

  def start_link(test, opts \\ []), do: GenServer.start_link(__MODULE__, {test, opts})

  def attach(agent, provider), do: GenServer.call(agent, {:attach, provider})
  def reset(agent), do: GenServer.call(agent, :reset)
  def received(agent), do: GenServer.call(agent, :received)
  def exit(agent, code), do: GenServer.call(agent, {:exit, code})
  def release(agent, mode \\ :ok), do: GenServer.call(agent, {:release, mode})
  def set_cost(agent, cost), do: GenServer.call(agent, {:set_cost, cost})
  def report(agent, update), do: GenServer.call(agent, {:report, update})
  def say(agent, text), do: GenServer.call(agent, {:say, text})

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
       says: Keyword.get(opts, :says, []),
       refuses_resume: Keyword.get(opts, :refuses_resume, false),
       cost: opts[:cost],
       between: opts[:between],
       hold: Keyword.get(opts, :hold, false),
       permission: Keyword.get(opts, :permission, false),
       capabilities: Keyword.get(opts, :capabilities, %{"session" => %{"mcp" => %{"acp" => %{}}}})
     }}
  end

  @impl true
  def handle_call({:attach, provider}, _from, state),
    do: {:reply, :ok, %{state | provider: provider}}

  def handle_call(:reset, _from, state), do: {:reply, :ok, start_over(state)}

  def handle_call(:received, _from, state), do: {:reply, state.received, state}

  def handle_call({:release, _mode}, _from, %{held: false} = state), do: {:reply, :ok, state}

  def handle_call({:release, :ok}, _from, state), do: {:reply, :ok, stop(%{state | held: false})}

  def handle_call({:release, :error}, _from, state) do
    update = %{state: "idle", stopReason: "error", error: %{code: -32_000, message: "boom"}}
    {:reply, :ok, state_update(%{state | held: false}, update)}
  end

  def handle_call({:report, update}, _from, state), do: {:reply, :ok, state_update(state, update)}

  def handle_call({:say, text}, _from, state), do: {:reply, :ok, write_text(state, text)}

  def handle_call({:set_cost, cost}, _from, state), do: {:reply, :ok, %{state | cost: cost}}

  def handle_call({:exit, code}, _from, state) do
    notify_exit(state, code)
    {:reply, :ok, %{state | exited: code}}
  end

  def handle_call({:attach_reply, last_received}, _from, state) do
    Process.send_after(self(), {:replay, last_received, state.exited}, 30)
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
    ScriptedWorkbenchProvider.notify_async(state.provider, "messages/ack", %{
      "workbenchId" => state.workbench_id,
      "lastReceived" => state.received
    })

    {:noreply, state}
  end

  def handle_info({:from_matara, "workbench/create", %{"workbenchId" => id}} = event, state) do
    send(state.test, event)
    {:noreply, %{state | workbench_id: id}}
  end

  def handle_info({:replay, last_received, exited}, state) do
    if exited, do: notify_exit(state, exited)

    for {seq, message} <- Enum.reverse(state.history), seq > last_received do
      notify(state, seq, message)
    end

    {:noreply, state}
  end

  def handle_info({:from_matara, "agent/start", _params} = event, state) do
    send(state.test, event)
    {:noreply, if(state.exited, do: start_over(state), else: state)}
  end

  def handle_info({:from_matara, _method, _params} = event, state) do
    send(state.test, event)
    {:noreply, state}
  end

  def handle_info(other, state) do
    send(state.test, other)
    {:noreply, state}
  end

  defp start_over(state),
    do: %{state | seq: 0, received: 0, history: [], held: false, exited: nil}

  defp handle_acp(%{"method" => "initialize", "id" => id}, state) do
    reply(state, id, %{
      protocolVersion: 2,
      info: %{name: "scripted", version: "1"},
      capabilities: state.capabilities
    })
  end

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

  defp handle_acp(%{"method" => "session/resume", "id" => id} = message, state) do
    send(state.test, {:session_resume, message["params"]})

    if state.refuses_resume,
      do: send_client(state, %{jsonrpc: "2.0", id: id, error: %{code: -32_002, message: "gone"}}),
      else: reply(state, id, %{configOptions: model_options()})
  end

  defp handle_acp(%{"method" => "session/prompt", "id" => id, "params" => params}, state) do
    send(state.test, {:prompt, params["prompt"]})
    state = reply(state, id, %{messageId: "message-#{id}"})
    state = state_update(state, %{state: "running"})
    state = if state.cost, do: usage(state), else: state

    cond do
      state.permission -> ask_permission(state)
      state.hold -> %{state | held: true}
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

  defp next_tool_call(%{says: [text | says]} = state),
    do: %{state | says: says} |> write_text(text) |> call_tool()

  defp next_tool_call(state), do: call_tool(state)

  defp write_text(state, text) do
    session_update(state, %{
      sessionUpdate: "agent_message_chunk",
      messageId: "said-#{state.seq}",
      content: %{type: "text", text: text}
    })
  end

  defp call_tool(%{tool_calls: [{name, arguments} | rest]} = state) do
    id = "tool-#{length(rest)}"

    request = %{
      jsonrpc: "2.0",
      id: id,
      method: "mcp/message",
      params: %{
        serverId: "matara",
        requestId: id,
        method: "tools/call",
        params: %{name: name, arguments: arguments}
      }
    }

    send_client(%{state | tool_calls: rest}, request)
  end

  defp call_tool(state), do: stop(state)

  defp stop(state), do: state_update(state, %{state: "idle", stopReason: "end_turn"})

  defp ask_permission(state) do
    send_client(state, %{
      jsonrpc: "2.0",
      id: "perm-1",
      method: "session/request_permission",
      params: %{
        sessionId: "s1",
        title: "Allow?",
        options: [
          %{optionId: "no", name: "Reject", kind: "reject_once"},
          %{optionId: "yes", name: "Allow", kind: "allow_once"}
        ]
      }
    })
  end

  defp usage(state), do: session_update(state, %{sessionUpdate: "usage_update", cost: state.cost})

  defp state_update(state, update),
    do: session_update(state, Map.put(update, :sessionUpdate, "state_update"))

  defp session_update(state, update) do
    send_client(state, %{
      jsonrpc: "2.0",
      method: "session/update",
      params: %{sessionId: "s1", update: update}
    })
  end

  defp model_options(current \\ "default") do
    [
      %{
        "configId" => "model",
        "name" => "Model",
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
    ScriptedWorkbenchProvider.notify_async(state.provider, "agent/exited", %{
      "workbenchId" => state.workbench_id,
      "exitCode" => code
    })
  end

  defp notify(state, seq, message) do
    ScriptedWorkbenchProvider.notify_async(state.provider, "client/message", %{
      "workbenchId" => state.workbench_id,
      "seq" => seq,
      "message" => message
    })
  end
end
