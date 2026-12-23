defmodule MataraWeb.ScriptedExtension do
  @moduledoc false
  @behaviour Plug

  import ExUnit.Callbacks, only: [start_supervised!: 1]

  alias __MODULE__.Socket

  def start! do
    server =
      start_supervised!(
        {Bandit, plug: {__MODULE__, self()}, port: 0, ip: :loopback, startup_log: false}
      )

    {:ok, {_address, port}} = ThousandIsland.listener_info(server)
    "ws://127.0.0.1:#{port}/matara"
  end

  def push(socket, message), do: send(socket, {:push, message})

  def answer_initialize(socket, %{"id" => id}, result \\ %{}) do
    result = Map.merge(%{"protocolVersion" => 1, "hooks" => []}, result)
    push(socket, %{"jsonrpc" => "2.0", "id" => id, "result" => result})
  end

  def disconnect(socket), do: send(socket, :disconnect)

  @impl Plug
  def init(owner), do: owner

  @impl Plug
  def call(conn, owner) do
    authorization = Plug.Conn.get_req_header(conn, "authorization")
    send(owner, {:extension_upgrade, conn.request_path, authorization})
    WebSockAdapter.upgrade(conn, Socket, owner, [])
  end

  defmodule Socket do
    @moduledoc false
    @behaviour WebSock

    @impl WebSock
    def init(owner) do
      send(owner, {:extension_connected, self()})
      {:ok, owner}
    end

    @impl WebSock
    def handle_in({text, [opcode: :text]}, owner) do
      send(owner, {:from_matara, self(), JSON.decode!(text)})
      {:ok, owner}
    end

    @impl WebSock
    def handle_info({:push, message}, owner), do: {:push, {:text, JSON.encode!(message)}, owner}
    def handle_info(:disconnect, owner), do: {:stop, :normal, owner}

    @impl WebSock
    def terminate(_reason, owner), do: send(owner, {:extension_closed, self()})
  end
end
