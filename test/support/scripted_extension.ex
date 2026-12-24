defmodule MataraWeb.ScriptedExtension do
  @moduledoc false
  @behaviour Plug

  import ExUnit.Callbacks, only: [start_supervised!: 1]

  alias __MODULE__.Socket

  def start!(options \\ []) do
    http = Keyword.get(options, :http, &Plug.Conn.send_resp(&1, 200, "ok"))
    plug = {__MODULE__, {self(), Keyword.get(options, :status, 101), http}}

    server =
      start_supervised!(
        Supervisor.child_spec(
          {Bandit, plug: plug, port: 0, ip: :loopback, startup_log: false},
          id: make_ref()
        )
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
  def init(options), do: options

  @impl Plug
  def call(conn, {owner, status, http}) do
    if Plug.Conn.get_req_header(conn, "upgrade") == [],
      do: answer_http(conn, owner, http),
      else: upgrade(conn, owner, status)
  end

  defp answer_http(conn, owner, http) do
    {:ok, body, conn} = Plug.Conn.read_body(conn, length: 2_000_000)

    send(
      owner,
      {:extension_request,
       %{
         method: conn.method,
         path: conn.request_path,
         query: conn.query_string,
         headers: conn.req_headers,
         body: body
       }}
    )

    http.(conn)
  end

  defp upgrade(conn, owner, status) do
    authorization = Plug.Conn.get_req_header(conn, "authorization")
    send(owner, {:extension_upgrade, conn.request_path, authorization})

    if status == 101,
      do: WebSockAdapter.upgrade(conn, Socket, owner, []),
      else: Plug.Conn.send_resp(conn, status, "")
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
