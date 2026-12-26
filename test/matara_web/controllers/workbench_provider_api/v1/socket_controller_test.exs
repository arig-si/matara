defmodule MataraWeb.WorkbenchProviderApi.V1.SocketControllerTest do
  use MataraWeb.ConnCase, async: false

  import Matara.WorkbenchProvidersFixtures
  import MataraWeb.WorkbenchProviderClient

  alias Matara.Access.Scope
  alias Matara.Access.Tokens
  alias Matara.WorkbenchProviders
  alias MataraWeb.WorkbenchProviderClient

  @owner %Scope{kind: :user, role: :owner}

  defmodule FrameLog do
    @moduledoc false

    def log(%{msg: msg}, %{config: %{test: test}}) do
      if inspect(msg) =~ "max_frame_size_exceeded", do: send(test, :max_frame_size_logged)
      :ok
    end
  end

  setup do
    server =
      start_supervised!(
        {Bandit, plug: MataraWeb.Endpoint, port: 0, ip: :loopback, startup_log: false}
      )

    {:ok, {_address, port}} = ThousandIsland.listener_info(server)

    provider = workbench_provider_fixture(@owner, %{name: "home"})
    %{port: port, provider: provider, token: issue_token(provider)}
  end

  test "a provider connects and initializes", ctx do
    client = open(ctx)
    refute connected?(ctx)

    client = send_message(client, initialize(1))
    {reply, client} = receive_message(client)

    assert reply == %{
             "jsonrpc" => "2.0",
             "id" => 1,
             "result" => %{
               "protocolVersion" => 1,
               "workbenchProvider" => %{"id" => to_string(ctx.provider.id), "name" => "home"}
             }
           }

    assert connected?(ctx)

    {request, _client} = receive_message(client)
    assert %{"jsonrpc" => "2.0", "id" => _, "method" => "offers/list"} = request
  end

  test "a connection that does not initialize is closed", ctx do
    ctx |> open() |> assert_closed(4000)
    refute connected?(ctx)
  end

  test "an unsupported protocol version gets an error and closes", ctx do
    client = ctx |> open() |> send_message(initialize(2))
    {reply, client} = receive_message(client)

    assert %{"id" => 1, "error" => %{"code" => -32_000, "data" => %{"supported" => [1]}}} = reply

    assert_closed(client, 4001)
    refute connected?(ctx)
  end

  test "an initialize without a protocol version gets an error and stays open", ctx do
    client = open(ctx)

    {reply, client} =
      client
      |> send_message(%{jsonrpc: "2.0", id: "a", method: "initialize", params: %{}})
      |> receive_message()

    assert %{"id" => "a", "error" => %{"code" => -32_602}} = reply

    {reply, _client} = client |> send_message(initialize(1)) |> receive_message()
    assert %{"result" => _} = reply
  end

  test "broken requests, unknown methods and unknown notifications", ctx do
    client = open(ctx)

    {reply, client} = client |> send_text("{") |> receive_message()
    assert %{"id" => nil, "error" => %{"code" => -32_700}} = reply

    {reply, client} = client |> send_message([]) |> receive_message()
    assert %{"id" => nil, "error" => %{"code" => -32_600}} = reply

    {reply, client} = client |> send_message(request(2, "offer")) |> receive_message()
    assert %{"id" => 2, "error" => %{"code" => -32_601, "message" => "Method not found"}} = reply

    client =
      client
      |> initialized()
      |> send_message(%{jsonrpc: "2.0", method: "offer"})
      |> send_message(%{jsonrpc: "2.0", id: 9, result: %{}})

    {reply, _client} = client |> send_message(initialize(1)) |> receive_message()
    assert %{"id" => 1, "error" => %{"code" => -32_600}} = reply
  end

  test "a broken reply closes the connection", ctx do
    ctx
    |> open()
    |> initialized()
    |> send_message(%{id: 1, result: %{}})
    |> assert_closed(1002)

    assert_disconnected(ctx)
  end

  test "a message over 8,000,000 bytes closes the connection with 1009", ctx do
    :ok = :logger.add_handler(:frame_log, __MODULE__.FrameLog, %{config: %{test: self()}})
    on_exit(fn -> :logger.remove_handler(:frame_log) end)

    log =
      ExUnit.CaptureLog.capture_log(fn ->
        client = ctx |> open() |> initialized()
        client = send_text(client, String.duplicate("a", 8_000_001))
        assert_closed(client, 1009)
        assert_disconnected(ctx)
        assert_receive :max_frame_size_logged, 2_000
      end)

    assert log =~ "max_frame_size_exceeded"
  end

  test "compression is not negotiated", ctx do
    {:ok, client} =
      WorkbenchProviderClient.connect(ctx.port, bearer(ctx.token.token),
        extensions: [Mint.WebSocket.PerMessageDeflate]
      )

    assert client.websocket.extensions == []
  end

  test "a binary frame closes the connection", ctx do
    ctx |> open() |> send_frame({:binary, "{}"}) |> assert_closed(1003)
  end

  test "a new connection replaces the old one once it initializes", ctx do
    old = ctx |> open() |> initialized()
    new = open(ctx)

    {reply, old} = old |> send_message(request(5, "offer")) |> receive_message()
    assert %{"id" => 5} = reply

    new = initialized(new)
    assert_closed(old, 4002)
    assert connected?(ctx)

    {reply, _new} = new |> send_message(request(6, "offer")) |> receive_message()
    assert %{"id" => 6} = reply
    assert connected?(ctx)
  end

  test "revoking another token keeps the connection and revoking its own closes it", ctx do
    client = ctx |> open() |> initialized()

    revoke(issue_token(ctx.provider))

    {reply, client} = client |> send_message(request(5, "offer")) |> receive_message()
    assert %{"id" => 5} = reply

    revoke(ctx.token)

    assert_closed(client, 4003)
    assert_disconnected(ctx)
  end

  test "a token revoked before initialize does not connect", ctx do
    client = open(ctx)
    revoke(ctx.token)

    assert_closed(client, 4003)
    refute connected?(ctx)
  end

  test "deleting the provider closes the connection", ctx do
    client = ctx |> open() |> initialized()

    {:ok, _} = WorkbenchProviders.delete_workbench_provider(@owner, ctx.provider)

    assert_closed(client, 4003)
  end

  test "a provider deleted before initialize does not connect", ctx do
    client = open(ctx)
    {:ok, _} = WorkbenchProviders.delete_workbench_provider(@owner, ctx.provider)

    assert_closed(client, 4003)
  end

  test "pings keep the connection open and silence closes it", ctx do
    client = ctx |> open() |> initialized()

    client =
      Enum.reduce(1..3, client, fn _, client ->
        Process.sleep(900)
        {{:pong, "beat"}, client} = client |> send_frame({:ping, "beat"}) |> receive_frame()
        client
      end)

    assert connected?(ctx)

    assert_closed(client, 1002)
    assert_disconnected(ctx)
  end

  defp open(ctx) do
    {:ok, client} = WorkbenchProviderClient.connect(ctx.port, bearer(ctx.token.token))
    client
  end

  defp request(id, method), do: %{jsonrpc: "2.0", id: id, method: method}

  defp initialize(version),
    do: Map.put(request(1, "initialize"), :params, %{protocolVersion: version})

  defp initialized(client) do
    {%{"result" => _}, client} = client |> send_message(initialize(1)) |> receive_message()
    {%{"id" => id, "method" => "offers/list"}, client} = receive_message(client)
    send_message(client, %{jsonrpc: "2.0", id: id, result: %{offers: []}})
  end

  defp bearer(token), do: [{"authorization", "Bearer #{token}"}]

  defp issue_token(provider) do
    {:ok, token} =
      WorkbenchProviders.create_workbench_provider_token(@owner, provider, %{"name" => "home-gpu"})

    token
  end

  defp revoke(%{id: id}) do
    {:ok, token} = Tokens.fetch(Scope.system(), id)
    {:ok, _} = WorkbenchProviders.delete_workbench_provider_token(@owner, token)
  end

  defp connected?(%{provider: provider}),
    do: WorkbenchProviders.get_workbench_provider!(@owner, provider.id).connected

  defp assert_disconnected(ctx, attempts \\ 50) do
    cond do
      not connected?(ctx) ->
        :ok

      attempts > 0 ->
        Process.sleep(20)
        assert_disconnected(ctx, attempts - 1)

      true ->
        flunk("still connected")
    end
  end
end
