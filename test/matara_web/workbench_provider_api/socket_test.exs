defmodule MataraWeb.WorkbenchProviderApi.V1.SocketTest do
  use MataraWeb.ConnCase, async: false

  import Matara.AcceptanceFixtures
  import MataraWeb.WorkbenchProviderClient

  alias MataraWeb.WorkbenchProviderClient

  @path "/workbench-providers"

  setup do
    server =
      start_supervised!(
        {Bandit, plug: MataraWeb.Endpoint, port: 0, ip: :loopback, startup_log: false}
      )

    {:ok, {_address, port}} = ThousandIsland.listener_info(server)

    {_user, owner} = owner_fixture()
    %{"id" => id} = resource(owner, :post, @path, %{"name" => "home"})
    token = issue_token(owner, id)

    %{port: port, owner: owner, id: id, token: token}
  end

  test "a provider connects and initializes", ctx do
    client = open(ctx)
    refute connected?(ctx)

    client = send_message(client, initialize(1))
    {reply, _client} = receive_message(client)

    assert reply == %{
             "jsonrpc" => "2.0",
             "id" => 1,
             "result" => %{
               "protocolVersion" => 1,
               "workbenchProvider" => %{"id" => ctx.id, "name" => "home"}
             }
           }

    assert connected?(ctx)

    assert [%{"connected" => true}] = resource(ctx.owner, :get, @path)
  end

  test "a missing or wrong token gets 401", ctx do
    assert {:error, 401} = WorkbenchProviderClient.connect(ctx.port, [])

    assert {:error, 401} =
             WorkbenchProviderClient.connect(ctx.port, bearer(String.duplicate("a", 43)))

    assert {:error, 401} = WorkbenchProviderClient.connect(ctx.port, bearer(user_token()))
  end

  test "a token whose provider was deleted gets 401", ctx do
    resource(ctx.owner, :delete, "#{@path}/#{ctx.id}")

    assert {:error, 401} = WorkbenchProviderClient.connect(ctx.port, bearer(ctx.token.raw))
  end

  test "a request that is not a WebSocket upgrade is refused", ctx do
    response =
      Req.get!("http://127.0.0.1:#{ctx.port}/workbench-provider/v1/socket",
        auth: {:bearer, ctx.token.raw}
      )

    assert response.status == 400
  end

  test "a provider token does not open the REST API", ctx do
    assert ctx.token.raw |> request(:get, @path) |> json_response(401)
  end

  test "a connection that does not initialize is closed", ctx do
    ctx |> open() |> assert_closed(4000)
  end

  test "an unsupported protocol version gets an error and closes", ctx do
    client = ctx |> open() |> send_message(initialize(2))
    {reply, client} = receive_message(client)

    assert %{
             "id" => 1,
             "error" => %{"code" => -32_000, "data" => %{"supported" => [1]}}
           } = reply

    assert_closed(client, 4001)
    refute connected?(ctx)
  end

  test "broken requests, unknown methods and unknown notifications", ctx do
    client = open(ctx)

    {reply, client} = client |> send_text("{") |> receive_message()
    assert %{"id" => nil, "error" => %{"code" => -32_700}} = reply

    {reply, client} = client |> send_message([]) |> receive_message()
    assert %{"id" => nil, "error" => %{"code" => -32_600}} = reply

    {reply, client} =
      client
      |> send_message(%{jsonrpc: "2.0", id: "a", method: "initialize", params: %{}})
      |> receive_message()

    assert %{"id" => "a", "error" => %{"code" => -32_602}} = reply

    {reply, client} =
      client |> send_message(%{jsonrpc: "2.0", id: 2, method: "offer"}) |> receive_message()

    assert %{"id" => 2, "error" => %{"code" => -32_601, "message" => "Method not found"}} = reply

    client = initialized(client)

    client =
      client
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

  test "a binary frame closes the connection", ctx do
    ctx |> open() |> send_frame({:binary, "{}"}) |> assert_closed(1003)
  end

  test "a new connection replaces the old one once it initializes", ctx do
    old = ctx |> open() |> initialized()
    new = open(ctx)

    {reply, old} =
      old |> send_message(%{jsonrpc: "2.0", id: 5, method: "offer"}) |> receive_message()

    assert %{"id" => 5} = reply

    new = initialized(new)
    assert_closed(old, 4002)
    assert connected?(ctx)

    {reply, _new} =
      new |> send_message(%{jsonrpc: "2.0", id: 6, method: "offer"}) |> receive_message()

    assert %{"id" => 6} = reply
    assert connected?(ctx)
  end

  test "revoking the token that opened the connection closes it", ctx do
    client = ctx |> open() |> initialized()
    other = issue_token(ctx.owner, ctx.id)

    resource(ctx.owner, :delete, "/tokens/#{other.id}")

    {reply, client} =
      client |> send_message(%{jsonrpc: "2.0", id: 5, method: "offer"}) |> receive_message()

    assert %{"id" => 5} = reply

    resource(ctx.owner, :delete, "/tokens/#{ctx.token.id}")

    assert_closed(client, 4003)
    assert_disconnected(ctx)
    assert {:error, 401} = WorkbenchProviderClient.connect(ctx.port, bearer(ctx.token.raw))
  end

  test "a token revoked before initialize does not connect", ctx do
    client = open(ctx)
    resource(ctx.owner, :delete, "/tokens/#{ctx.token.id}")

    assert_closed(client, 4003)
    refute connected?(ctx)
  end

  test "deleting the provider closes the connection", ctx do
    client = ctx |> open() |> initialized()

    resource(ctx.owner, :delete, "#{@path}/#{ctx.id}")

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
    {:ok, client} = WorkbenchProviderClient.connect(ctx.port, bearer(ctx.token.raw))
    client
  end

  defp initialize(version),
    do: %{jsonrpc: "2.0", id: 1, method: "initialize", params: %{protocolVersion: version}}

  defp initialized(client) do
    {%{"result" => _}, client} = client |> send_message(initialize(1)) |> receive_message()
    client
  end

  defp bearer(token), do: [{"authorization", "Bearer #{token}"}]

  defp issue_token(owner, provider_id) do
    %{"id" => id, "token" => raw} =
      resource(owner, :post, "#{@path}/#{provider_id}/tokens", %{"name" => "home-gpu"})

    %{id: id, raw: raw}
  end

  defp user_token do
    {_user, token} = owner_fixture()
    token
  end

  defp connected?(ctx), do: resource(ctx.owner, :get, "#{@path}/#{ctx.id}")["connected"]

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
