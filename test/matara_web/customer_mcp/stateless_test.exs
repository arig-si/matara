defmodule MataraWeb.CustomerMcp.StatelessTest do
  use MataraWeb.ConnCase, async: false

  import Matara.AcceptanceFixtures,
    only: [
      owner_fixture: 0,
      user: 1,
      user_token: 1,
      resource: 3,
      resource: 4,
      runtime_fixture: 1
    ]

  alias Matara.Work.Ids

  @path "/mcp"
  @protocol "2026-07-28"
  @legacy "2025-11-25"

  setup do
    server =
      start_supervised!(
        {Bandit, plug: @endpoint, ip: {127, 0, 0, 1}, port: 0, startup_log: false}
      )

    {:ok, {_ip, port}} = ThousandIsland.listener_info(server)
    {:ok, client: Req.new(base_url: "http://127.0.0.1:#{port}", retry: false)}
  end

  test "a client discovers the server without a handshake or a session", %{client: client} do
    {_, token} = owner_fixture()

    assert %{status: 200, body: %{"id" => 1, "result" => result}} =
             response = client |> bearer(token) |> call("server/discover")

    assert %{
             "supportedVersions" => [@protocol],
             "capabilities" => capabilities,
             "resultType" => "complete",
             "_meta" => %{
               "io.modelcontextprotocol/serverInfo" => %{"name" => "matara-customer"}
             }
           } = result

    assert capabilities == %{"tools" => %{}}
    assert Req.Response.get_header(response, "mcp-session-id") == []
    assert Req.Response.get_header(response, "cache-control") == ["no-store"]
  end

  test "tools/list matches the 2025-11-25 catalog", %{client: client} do
    {_, token} = owner_fixture()
    authenticated = bearer(client, token)

    assert %{"tools" => tools, "resultType" => "complete"} =
             result(authenticated, "tools/list")

    assert %{"tools" => ^tools} = authenticated |> legacy_session() |> legacy_result("tools/list")

    assert Enum.sort(Enum.map(tools, & &1["name"])) ==
             ~w(accept_work_order add_budget amend_work_order answer cancel_work_order create_work_order create_workbench_provider delete_workbench_provider get_work_order get_workbench_provider list_floors list_workbench_providers reject_work_order update_workbench_provider)
  end

  test "tool results and errors match 2025-11-25 over JSON and SSE", %{client: client} do
    {_, token} = owner_fixture()
    authenticated = bearer(client, token)
    resource(token, :post, "/floors", %{"name" => "Stateless MCP Floor"})
    session = legacy_session(authenticated)

    for params <- [
          %{"name" => "list_floors", "arguments" => %{}},
          %{"name" => "list_floors", "arguments" => %{"limit" => nil}},
          %{
            "name" => "get_work_order",
            "arguments" => %{"work_order_id" => to_string(Ids.new_work_order_id())}
          }
        ],
        accept <- ["application/json", "application/json, text/event-stream"] do
      expected = legacy_result(session, "tools/call", params)
      response = call(authenticated, "tools/call", params, accept: accept)

      assert response.status == 200
      assert %{"result" => result} = decode(response)
      assert %{"resultType" => "complete", "_meta" => %{}} = result
      assert Map.drop(result, ["resultType", "_meta"]) == expected
    end
  end

  test "each request acts as the User of its bearer with current permissions", %{
    client: client
  } do
    {_, owner_token} = owner_fixture()

    floor_id = staffed_floor(owner_token)

    member = user(:member)
    %{token: first} = user_token(member)
    %{token: second} = user_token(member)

    create = %{
      "name" => "create_work_order",
      "arguments" => %{
        "floor_id" => floor_id,
        "title" => "Stateless order",
        "request" => "Work",
        "budget_nano" => 1_000_000_000
      }
    }

    assert %{"isError" => false, "structuredContent" => %{"work_order_id" => order_id}} =
             client |> bearer(first) |> result("tools/call", create)

    get_order = %{"name" => "get_work_order", "arguments" => %{"work_order_id" => order_id}}

    assert %{"isError" => false, "structuredContent" => snapshot} =
             client |> bearer(second) |> result("tools/call", get_order)

    assert JSON.encode!(snapshot) =~ member.id

    member |> Ecto.Changeset.change(role: :viewer) |> Matara.Repo.update!()

    assert %{"isError" => true, "structuredContent" => %{"code" => "forbidden"}} =
             client |> bearer(first) |> result("tools/call", create)

    assert %{"isError" => false} = client |> bearer(second) |> result("tools/call", get_order)
  end

  test "every request requires a User bearer and an allowed origin", %{client: client} do
    {owner, token} = owner_fixture()
    unissued = 32 |> :crypto.strong_rand_bytes() |> Base.url_encode64(padding: false)

    for {denied, status} <- [
          {client, 401},
          {bearer(client, unissued), 401},
          {bearer(client, runtime_fixture(owner)), 403},
          {Req.merge(bearer(client, token), headers: [{"origin", "https://other.example"}]), 403}
        ],
        method <- ["server/discover", "tools/list"] do
      assert %{status: ^status} = call(denied, method)
    end

    allowed = Req.merge(bearer(client, token), headers: [{"origin", @endpoint.url()}])
    assert %{"tools" => [_ | _]} = result(allowed, "tools/list")
  end

  test "requests whose headers disagree with the body are refused", %{client: client} do
    {_, token} = owner_fixture()
    authenticated = bearer(client, token)
    params = %{"name" => "list_floors", "arguments" => %{}}

    for headers <- [
          [{"mcp-method", "tools/list"}],
          [{"mcp-name", "get_work_order"}],
          [{"mcp-protocol-version", "2025-11-25"}]
        ] do
      assert %{status: 400, body: %{"error" => %{"code" => -32_020}}} =
               call(authenticated, "tools/call", params, headers: headers)
    end

    assert %{
             status: 400,
             body: %{
               "error" => %{
                 "code" => -32_022,
                 "data" => %{"supported" => [@protocol], "requested" => "2099-01-01"}
               }
             }
           } = call(authenticated, "tools/list", %{}, version: "2099-01-01")

    message = %{"jsonrpc" => "2.0", "id" => 1, "method" => "tools/list", "params" => %{}}

    assert %{status: 400, body: %{"error" => %{"code" => -32_602}}} =
             Req.post!(authenticated,
               url: @path,
               json: message,
               headers: [
                 {"accept", "application/json"},
                 {"mcp-protocol-version", @protocol},
                 {"mcp-method", "tools/list"}
               ]
             )
  end

  test "oversized integer amounts give the same tool input errors", %{client: client} do
    {_, token} = owner_fixture()
    authenticated = bearer(client, token)
    order = to_string(Ids.new_work_order_id())
    oversized = String.duplicate("9", 60)

    for {delta, code} <- [
          {oversized, "invalid_input"},
          {"9223372036854775808", "invalid_input"},
          {"9223372036854775807", "not_found"}
        ] do
      body = """
      {"jsonrpc":"2.0","id":"amount","method":"tools/call","params":{
        "_meta":#{JSON.encode!(meta())},
        "name":"add_budget","arguments":{"work_order_id":"#{order}","delta_nano":#{delta}}
      }}
      """

      assert %{
               status: 200,
               body: %{
                 "id" => "amount",
                 "result" => %{"isError" => true, "structuredContent" => %{"code" => ^code}}
               }
             } =
               Req.post!(authenticated,
                 url: @path,
                 body: body,
                 headers: [
                   {"accept", "application/json"},
                   {"content-type", "application/json"},
                   {"mcp-protocol-version", @protocol},
                   {"mcp-method", "tools/call"},
                   {"mcp-name", "add_budget"}
                 ]
               )
    end
  end

  test "older clients cannot negotiate 2026-07-28 through initialize", %{client: client} do
    {_, token} = owner_fixture()

    assert %{status: 200, body: %{"result" => %{"protocolVersion" => @legacy}}} =
             client |> bearer(token) |> initialize(@protocol)
  end

  defp staffed_floor(token) do
    %{"id" => floor} =
      resource(token, :post, "/floors", %{"name" => "Stateless Permissions Floor"})

    [%{"id" => revision}] = resource(token, :get, "/floors/#{floor}/revisions")
    [%{"id" => group}] = resource(token, :get, "/revisions/#{revision}/groups")

    %{"id" => station} =
      resource(token, :post, "/revisions/#{revision}/stations", %{
        "group_id" => group,
        "name" => "lead",
        "prompt" => "Do the work."
      })

    resource(token, :patch, "/groups/#{group}", %{"root_station_id" => station})
    floor
  end

  defp bearer(client, token),
    do: Req.merge(client, headers: [{"authorization", "Bearer #{token}"}])

  defp meta,
    do: %{
      "io.modelcontextprotocol/protocolVersion" => @protocol,
      "io.modelcontextprotocol/clientCapabilities" => %{},
      "io.modelcontextprotocol/clientInfo" => %{"name" => "stateless-test", "version" => "1"}
    }

  defp result(client, method, params \\ %{}) do
    assert %{status: 200, body: %{"jsonrpc" => "2.0", "id" => 1, "result" => result}} =
             call(client, method, params)

    result
  end

  defp call(client, method, params \\ %{}, opts \\ []) do
    message = %{
      "jsonrpc" => "2.0",
      "id" => 1,
      "method" => method,
      "params" => Map.put(params, "_meta", meta())
    }

    name = if method == "tools/call", do: [{"mcp-name", params["name"]}], else: []

    headers =
      Enum.uniq_by(
        Keyword.get(opts, :headers, []) ++
          [
            {"accept", Keyword.get(opts, :accept, "application/json")},
            {"mcp-protocol-version", Keyword.get(opts, :version, @protocol)},
            {"mcp-method", method}
            | name
          ],
        &elem(&1, 0)
      )

    Req.post!(client, url: @path, json: message, headers: headers)
  end

  defp decode(%{body: body} = response) do
    case Req.Response.get_header(response, "content-type") do
      ["text/event-stream" <> _] ->
        [data] = for "data: " <> data <- String.split(body, "\n"), do: data
        JSON.decode!(data)

      _ ->
        body
    end
  end

  defp initialize(client, protocol) do
    legacy_rpc(client, "initialize", %{
      "protocolVersion" => protocol,
      "capabilities" => %{},
      "clientInfo" => %{"name" => "stateless-test", "version" => "1"}
    })
  end

  defp legacy_session(client) do
    assert %{status: 200} = response = initialize(client, @legacy)
    [session_id] = Req.Response.get_header(response, "mcp-session-id")

    session =
      Req.merge(client,
        headers: [{"mcp-session-id", session_id}, {"mcp-protocol-version", @legacy}]
      )

    assert %{status: 202} = legacy_rpc(session, "notifications/initialized")
    session
  end

  defp legacy_result(session, method, params \\ %{}) do
    assert %{status: 200, body: %{"result" => result}} = legacy_rpc(session, method, params)
    result
  end

  defp legacy_rpc(client, method, params \\ %{}) do
    message = %{"jsonrpc" => "2.0", "method" => method, "params" => params}

    message =
      if method == "notifications/initialized", do: message, else: Map.put(message, "id", 1)

    Req.post!(client, url: @path, json: message, headers: [{"accept", "application/json"}])
  end
end
