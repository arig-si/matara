defmodule MataraWeb.ScriptedWorkbenchProvider do
  @moduledoc false
  use GenServer

  import ExUnit.Callbacks, only: [start_supervised!: 1]

  alias MataraWeb.ScriptedAgent
  alias MataraWeb.WorkbenchProviderClient
  alias Mint.HTTP
  alias Mint.WebSocket
  alias Phoenix.Ecto.SQL.Sandbox

  @ping_interval_ms 500

  defstruct [:conn, :ref, :websocket, :owner, script: %{}, offers: [], held: %{}]

  def start_server! do
    server =
      start_supervised!(
        {Bandit, plug: MataraWeb.Endpoint, port: 0, ip: :loopback, startup_log: false}
      )

    {:ok, {_address, port}} = ThousandIsland.listener_info(server)
    port
  end

  def connect!(port, token, opts \\ []) do
    owner = self()

    opts =
      opts
      |> Keyword.put(:port, port)
      |> Keyword.put(:token, token)
      |> Keyword.put(:sandbox, sandbox_metadata(owner))

    start_supervised!(%{
      id: make_ref(),
      start: {__MODULE__, :start_link, [Keyword.put_new(opts, :owner, owner)]},
      restart: :temporary
    })
  end

  defp sandbox_metadata(owner),
    do: Sandbox.encode_metadata(Sandbox.metadata_for(Matara.Repo, owner))

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts)

  def script(provider, method, handler), do: GenServer.call(provider, {:script, method, handler})

  def notify(provider, method, params \\ %{}),
    do: GenServer.call(provider, {:notify, method, params})

  def notify_async(provider, method, params),
    do: GenServer.cast(provider, {:notify, method, params})

  def reply(provider, tag, reply), do: GenServer.call(provider, {:reply, tag, reply})

  def reply_to(provider, id, reply), do: GenServer.call(provider, {:reply_to, id, reply})

  def send_text(provider, text), do: GenServer.call(provider, {:send_text, text})

  def offer(name, labels \\ %{}, capacity \\ 1),
    do: %{"name" => name, "labels" => labels, "capacity" => capacity}

  def workbench(workbench_id, offer, state \\ "ready", reference \\ "ref"),
    do: %{
      "workbenchId" => workbench_id,
      "offer" => offer,
      "state" => state,
      "reference" => reference
    }

  @impl true
  def init(opts) do
    headers = [
      {"authorization", "Bearer #{Keyword.fetch!(opts, :token).token}"},
      {"user-agent", Keyword.fetch!(opts, :sandbox)}
    ]

    {:ok, client} = WorkbenchProviderClient.connect(Keyword.fetch!(opts, :port), headers)

    client =
      WorkbenchProviderClient.send_message(client, %{
        jsonrpc: "2.0",
        id: 1,
        method: "initialize",
        params: %{protocolVersion: 1}
      })

    {%{"result" => _}, client} = WorkbenchProviderClient.receive_message(client)
    {:ok, conn} = HTTP.set_mode(client.conn, :active)

    state = %__MODULE__{
      conn: conn,
      ref: client.ref,
      websocket: client.websocket,
      owner: Keyword.fetch!(opts, :owner),
      script: Keyword.get(opts, :script, %{}),
      offers: Keyword.get(opts, :offers, [])
    }

    if agent = opts[:agent], do: ScriptedAgent.attach(agent, self())

    schedule_ping()
    {:ok, state, {:continue, {:frames, client.frames}}}
  end

  @impl true
  def handle_continue({:frames, frames}, state), do: handle_frames(frames, state)

  @impl true
  def handle_call({:script, method, handler}, _from, state),
    do: {:reply, :ok, %{state | script: Map.put(state.script, method, handler)}}

  def handle_call({:notify, method, params}, _from, state) do
    state = send_json(%{jsonrpc: "2.0", method: method, params: params}, state)
    {:reply, :ok, state}
  end

  def handle_call({:reply, tag, reply}, _from, state),
    do: {:reply, :ok, send_reply(Map.fetch!(state.held, tag), reply, state)}

  def handle_call({:reply_to, id, reply}, _from, state),
    do: {:reply, :ok, send_reply(id, reply, state)}

  def handle_call({:send_text, text}, _from, state),
    do: {:reply, :ok, send_frame({:text, text}, state)}

  @impl true
  def handle_cast({:notify, method, params}, state),
    do: {:noreply, send_json(%{jsonrpc: "2.0", method: method, params: params}, state)}

  @impl true
  def handle_info(:ping, state) do
    schedule_ping()
    {:noreply, send_frame({:ping, "beat"}, state)}
  end

  def handle_info(message, state) do
    case WebSocket.stream(state.conn, message) do
      {:ok, conn, responses} ->
        state = %{state | conn: conn}

        responses
        |> Enum.reduce({[], state}, fn
          {:data, ref, data}, {frames, state} when ref == state.ref ->
            {:ok, websocket, decoded} = WebSocket.decode(state.websocket, data)
            {frames ++ decoded, %{state | websocket: websocket}}

          _other, acc ->
            acc
        end)
        |> then(fn {frames, state} -> handle_frames(frames, state) end)

      {:error, conn, _reason, _responses} ->
        send(state.owner, {:provider_closed, nil})
        {:stop, :normal, %{state | conn: conn}}

      :unknown ->
        {:noreply, state}
    end
  end

  defp handle_frames(frames, state) do
    Enum.reduce_while(frames, {:noreply, state}, fn frame, {:noreply, state} ->
      case handle_frame(frame, state) do
        {:ok, state} -> {:cont, {:noreply, state}}
        {:stop, state} -> {:halt, {:stop, :normal, state}}
      end
    end)
  end

  defp handle_frame({:close, code, _reason}, state) do
    send(state.owner, {:provider_closed, code})
    {:stop, state}
  end

  defp handle_frame({:ping, data}, state), do: {:ok, send_frame({:pong, data}, state)}
  defp handle_frame({:pong, _data}, state), do: {:ok, state}

  defp handle_frame({:text, text}, state) do
    message = JSON.decode!(text)
    send(state.owner, {:from_matara, message["method"], message["params"]})

    case message do
      %{"id" => id, "method" => method} -> {:ok, answer(id, method, message["params"], state)}
      _ -> {:ok, state}
    end
  end

  defp answer(id, method, params, state) do
    case run_script(method, params, state) do
      :no_answer -> state
      {:hold, tag} -> %{state | held: Map.put(state.held, tag, id)}
      reply -> send_reply(id, reply, state)
    end
  end

  defp send_reply(id, reply, state), do: send_json(Map.put(reply_body(reply), :id, id), state)

  defp run_script(method, params, state) do
    case Map.fetch(state.script, method) do
      {:ok, handler} when is_function(handler, 1) -> handler.(params)
      {:ok, handler} -> handler
      :error when method == "offers/list" -> {:ok, %{"offers" => state.offers}}
      :error -> {:error, -32_601, "Method not found"}
    end
  end

  defp reply_body({:ok, result}), do: %{jsonrpc: "2.0", result: result}

  defp reply_body({:error, code, message}),
    do: %{jsonrpc: "2.0", error: %{code: code, message: message}}

  defp reply_body({:error, code, message, data}),
    do: %{jsonrpc: "2.0", error: %{code: code, message: message, data: data}}

  defp send_json(message, state), do: send_frame({:text, JSON.encode!(message)}, state)

  defp send_frame(frame, state) do
    {:ok, websocket, data} = WebSocket.encode(state.websocket, frame)
    {:ok, conn} = WebSocket.stream_request_body(state.conn, state.ref, data)
    %{state | conn: conn, websocket: websocket}
  end

  defp schedule_ping, do: Process.send_after(self(), :ping, @ping_interval_ms)
end
