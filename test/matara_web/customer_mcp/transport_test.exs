defmodule MataraWeb.CustomerMcp.TransportTest do
  use MataraWeb.ConnCase, async: false

  import Matara.AcceptanceFixtures,
    only: [
      owner_fixture: 0,
      user: 1,
      user_token: 1,
      resource: 3,
      resource: 4,
      runtime_fixture: 1,
      runtime_resource: 4
    ]

  alias Matara.Work.Ids

  @path "/mcp"
  @protocol "2025-11-25"
  @protocols ~w(2025-03-26 2025-06-18 2025-11-25)

  setup do
    server =
      start_supervised!(
        {Bandit, plug: @endpoint, ip: {127, 0, 0, 1}, port: 0, startup_log: false}
      )

    {:ok, {_ip, port}} = ThousandIsland.listener_info(server)
    {:ok, client: Req.new(base_url: "http://127.0.0.1:#{port}", retry: false)}
  end

  test "a User negotiates each runner protocol with tools as the only capability", %{
    client: client
  } do
    {_, token} = owner_fixture()
    authenticated = bearer(client, token)

    for protocol <- @protocols do
      session = open_session(authenticated, @path, protocol)
      assert %{"tools" => [_ | _]} = rpc_result(session, @path, "tools/list")
    end

    assert %{status: 200, body: %{"result" => %{"protocolVersion" => @protocol}}} =
             initialize(authenticated, @path, "2026-07-28")
  end

  test "a User can list the nine immediate tools and read a Floor", %{client: client} do
    {_, token} = owner_fixture()

    %{"name" => name} =
      resource(token, :post, "/floors", %{"name" => "User MCP Transport Floor"})

    session = client |> bearer(token) |> open_session(@path)

    assert %{"tools" => tools} = rpc_result(session, @path, "tools/list")

    assert Enum.sort(Enum.map(tools, &Map.fetch!(&1, "name"))) ==
             ~w(accept_work_order add_budget amend_work_order answer cancel_work_order create_work_order get_work_order list_floors reject_work_order)

    call = %{"name" => "list_floors", "arguments" => %{}}
    assert %{"content" => content} = result = rpc_result(session, @path, "tools/call", call)
    refute result["isError"] == true
    assert JSON.encode!([content, result["structuredContent"]]) =~ name
  end

  test "origin handling matches the runner binding", %{client: client} do
    {_, token} = owner_fixture()
    authenticated = bearer(client, token)
    allowed = Req.merge(authenticated, headers: [{"origin", @endpoint.url()}])

    assert %{"tools" => [_ | _]} =
             allowed |> open_session(@path) |> rpc_result(@path, "tools/list")

    denied = Req.merge(authenticated, headers: [{"origin", "https://other.example"}])
    assert %{status: 403} = initialize(denied, @path, @protocol)

    session = open_session(authenticated, @path)

    assert %{status: 403} =
             session
             |> Req.merge(headers: [{"origin", "https://other.example"}])
             |> rpc(@path, "tools/list")
  end

  test "a User discovers and answers a direction sent by the root Runner", %{client: client} do
    {owner, token} = owner_fixture()
    {runner_token, runner_path, order_id, root_id} = runner_fixture(owner, token)
    runner = client |> bearer(runner_token) |> open_session(runner_path)
    customer = client |> bearer(token) |> open_session(@path)
    direction = "Use the signed release. Confirm when ready."

    assert %{"isError" => false} =
             rpc_result(runner, runner_path, "tools/call", %{
               "name" => "ask",
               "arguments" => %{"text" => direction, "wait" => true}
             })

    get_order = %{"name" => "get_work_order", "arguments" => %{"work_order_id" => order_id}}

    assert %{
             "isError" => false,
             "structuredContent" => %{
               "needs_you" => %{
                 "asks" => %{
                   "data" => [
                     %{
                       "ask_id" => ask_id,
                       "work_item_id" => ^root_id,
                       "text" => ^direction,
                       "wait" => true,
                       "state" => "open"
                     }
                   ],
                   "next_after" => nil
                 }
               }
             }
           } = rpc_result(customer, @path, "tools/call", get_order)

    assert %{
             "isError" => false,
             "structuredContent" => %{
               "ask_id" => ^ask_id,
               "state" => "answered",
               "answer" => "Signed release ready."
             }
           } =
             rpc_result(customer, @path, "tools/call", %{
               "name" => "answer",
               "arguments" => %{"ask_id" => ask_id, "answer" => "Signed release ready."}
             })

    assert %{
             "isError" => false,
             "structuredContent" => %{"needs_you" => %{"asks" => %{"data" => []}}}
           } = rpc_result(customer, @path, "tools/call", get_order)
  end

  test "every request requires a valid User bearer even with an existing session", %{
    client: client
  } do
    {owner, token} = owner_fixture()
    unissued = 32 |> :crypto.strong_rand_bytes() |> Base.url_encode64(padding: false)
    invalid = bearer(client, unissued)
    runtime = bearer(client, runtime_fixture(owner))
    session = client |> bearer(token) |> open_session(@path)
    [session_id] = Req.Request.get_header(session, "mcp-session-id")

    for {denied, status} <- [{client, 401}, {invalid, 401}, {runtime, 403}] do
      assert %{status: ^status} = initialize(denied, @path, @protocol)

      assert %{status: ^status} =
               denied
               |> session_headers(session_id, @protocol)
               |> rpc(@path, "tools/list")
    end
  end

  test "a session is bound to its User and survives replacement of that User's bearer", %{
    client: client
  } do
    {_, owner} = owner_fixture()
    {_, other} = owner_fixture()

    %{"id" => user_id} =
      resource(owner, :post, "/users", %{"email" => "mcp-user@example.test"})

    issue = %{"kind" => "user", "subject_id" => user_id}
    %{"token" => token} = resource(owner, :post, "/tokens", issue)
    session = client |> bearer(token) |> open_session(@path)
    [session_id] = Req.Request.get_header(session, "mcp-session-id")

    assert %{status: 404} =
             client
             |> bearer(other)
             |> session_headers(session_id, @protocol)
             |> rpc(@path, "tools/list")

    %{"token" => replacement} = resource(owner, :post, "/tokens", issue)
    assert %{status: 401} = rpc(session, @path, "tools/list")
    assert %{status: 401} = client |> bearer(token) |> initialize(@path, @protocol)

    assert %{"tools" => [_ | _]} =
             client
             |> bearer(replacement)
             |> session_headers(session_id, @protocol)
             |> rpc_result(@path, "tools/list")
  end

  test "User and runner sessions are isolated even when the request uses the correct bearer", %{
    client: client
  } do
    {owner, token} = owner_fixture()
    {runner_token, runner_path, _order, _item} = runner_fixture(owner, token)
    runner = bearer(client, runner_token)
    user = bearer(client, token)
    runner_session = open_session(runner, runner_path)

    assert %{status: 403} = initialize(runner, @path, @protocol)
    assert %{status: 403} = initialize(user, runner_path, @protocol)
    user_session = open_session(user, @path)

    for {authenticated, path, foreign_session} <- [
          {user, @path, runner_session},
          {runner, runner_path, user_session}
        ] do
      [session_id] = Req.Request.get_header(foreign_session, "mcp-session-id")

      assert %{status: 404} =
               authenticated
               |> session_headers(session_id, @protocol)
               |> rpc(path, "tools/list")
    end

    assert %{"tools" => [_ | _]} = rpc_result(runner_session, runner_path, "tools/list")
    assert %{"tools" => [_ | _]} = rpc_result(user_session, @path, "tools/list")
  end

  test "POST negotiates JSON and SSE with complete tool results on each revision", %{
    client: client
  } do
    {_, token} = owner_fixture()
    client = bearer(client, token)

    for protocol <- @protocols do
      session = open_session(client, @path, protocol)

      body = """
      {
        "jsonrpc": "2.0",
        "id": "list-floors",
        "method": "tools/call",
        "params": {"name": "list_floors"}
      }
      """

      json = post_body(session, body, "application/json")
      sse = post_body(session, body, "application/json, text/event-stream")

      assert %{status: 200, body: %{"id" => "list-floors", "result" => result} = envelope} = json
      assert sse.status == 200
      assert Req.Response.get_header(sse, "cache-control") == ["no-store"]
      assert ["text/event-stream" <> _] = Req.Response.get_header(sse, "content-type")

      assert [data] =
               for("data: " <> data <- String.split(sse.body, "\n"), do: data)

      assert JSON.decode!(data) == envelope
      assert [public_id] = Req.Response.get_header(sse, "mcp-session-id")

      assert {:ok, {_, native_id}} =
               Phoenix.Token.verify(@endpoint, "customer MCP session", public_id)

      refute public_id == native_id

      assert %{"content" => [%{"type" => "text", "text" => text}], "isError" => false} = result
      assert %{"data" => [], "next_after" => nil} = JSON.decode!(text)

      if protocol == "2025-03-26" do
        refute Map.has_key?(result, "structuredContent")
      else
        assert result["structuredContent"] == JSON.decode!(text)
      end

      invalid = %{"name" => "list_floors", "arguments" => %{"after" => "bad"}}

      assert %{"content" => [%{"text" => error_text}], "isError" => true} =
               error = rpc_result(session, @path, "tools/call", invalid)

      assert %{
               "code" => "invalid_input",
               "message" => "Invalid input",
               "fields" => %{"after" => [_]}
             } =
               JSON.decode!(error_text)

      if protocol == "2025-03-26" do
        refute Map.has_key?(error, "structuredContent")
      else
        assert error["structuredContent"] == JSON.decode!(error_text)
      end
    end
  end

  test "component tools refuse bad input with a protocol error", %{client: client} do
    {_, token} = owner_fixture()
    session = client |> bearer(token) |> open_session(@path)
    order = to_string(Ids.new_work_order_id())

    for {tool, field, arguments} <- [
          {"answer", "ask_id", %{"ask_id" => "bad", "answer" => "Reply"}},
          {"answer", "answer", %{"ask_id" => to_string(Ids.new_ask_id())}},
          {"answer", "answer", %{"ask_id" => to_string(Ids.new_ask_id()), "answer" => 5}},
          {"list_floors", "limit", %{"limit" => 0}},
          {"list_floors", "limit", %{"limit" => 101}},
          {"list_floors", "limit", %{"limit" => 1.0}},
          {"list_floors", "limit", %{"limit" => "1"}},
          {"get_work_order", "work_order_id", %{}},
          {"get_work_order", "work_order_id",
           %{"work_order_id" => to_string(Ids.new_work_item_id())}},
          {"get_work_order", "limit", %{"work_order_id" => order, "limit" => 101}},
          {"get_work_order", "asks_after", %{"work_order_id" => order, "asks_after" => "bad"}},
          {"get_work_order", "approvals_after",
           %{"work_order_id" => order, "approvals_after" => "bad"}},
          {"get_work_order", "trouble_after",
           %{"work_order_id" => order, "trouble_after" => "bad"}}
        ] do
      call = %{"name" => tool, "arguments" => arguments}

      assert %{
               status: 200,
               body: %{
                 "id" => 1,
                 "error" => %{"code" => -32_602, "data" => %{"message" => message}}
               }
             } = rpc(session, @path, "tools/call", call)

      assert String.starts_with?(message, field <> ": ")
    end
  end

  test "method admission and DELETE enforce the User session lifecycle", %{client: client} do
    {_, token} = owner_fixture()
    authenticated = bearer(client, token)
    session = open_session(authenticated, @path)
    [public_id] = Req.Request.get_header(session, "mcp-session-id")

    for method <- [:get, :head, :put] do
      assert %{status: 405} = response = Req.request!(session, method: method, url: @path)
      assert Req.Response.get_header(response, "allow") == ["POST, DELETE"]
      assert Req.Response.get_header(response, "cache-control") == ["no-store"]
    end

    assert %{status: 400} = Req.delete!(authenticated, url: @path)

    assert %{status: 400} =
             session
             |> Req.merge(headers: %{"mcp-session-id" => [public_id, public_id]})
             |> rpc(@path, "tools/list")

    assert %{status: 403} =
             session
             |> Req.merge(headers: %{"origin" => [@endpoint.url(), @endpoint.url()]})
             |> rpc(@path, "tools/list")

    assert %{status: 401} =
             response = Req.delete!(session_headers(client, public_id, @protocol), url: @path)

    assert Req.Response.get_header(response, "www-authenticate") == ["Bearer"]
    assert %{status: 200} = Req.delete!(session, url: @path)
    assert %{status: 404} = Req.delete!(session, url: @path)
    assert %{status: 404} = rpc(session, @path, "tools/list")
    assert %{status: 404} = rpc(authenticated, @path, "tools/list")

    assert %{"tools" => [_ | _]} =
             authenticated |> open_session(@path) |> rpc_result(@path, "tools/list")
  end

  test "malformed documents and unsupported operations fail at the protocol boundary", %{
    client: client
  } do
    {_, token} = owner_fixture()
    session = client |> bearer(token) |> open_session(@path)

    for {body, code} <- [{"{", -32_700}, {"{} {}", -32_700}, {"[]", -32_600}] do
      assert %{status: 400, body: %{"id" => nil, "error" => %{"code" => ^code}}} =
               post_body(session, body, "application/json")
    end

    assert %{status: 413} = post_body(session, :binary.copy(" ", 8_000_001), "application/json")

    for {method, params} <- [
          {"tools/call", %{"name" => "wait_on_work_order"}},
          {"tools/call", %{"name" => "list_floors", "task" => %{}}},
          {"tasks/list", %{}},
          {"tasks/get", %{"taskId" => "unused"}}
        ] do
      assert %{body: %{"id" => 1, "error" => %{"code" => _}}} =
               rpc(session, @path, method, params)
    end
  end

  test "a Member demoted on a live session loses writes and retains reads", %{client: client} do
    {owner, token} = owner_fixture()
    runner_fixture(owner, token)
    member = user(:member)
    %{token: member_token} = user_token(member)
    session = client |> bearer(member_token) |> open_session(@path)

    assert %{"structuredContent" => %{"data" => [%{"id" => floor_id}]}} =
             rpc_result(session, @path, "tools/call", %{"name" => "list_floors"})

    create = %{
      "name" => "create_work_order",
      "arguments" => %{
        "floor_id" => floor_id,
        "title" => "Live role",
        "request" => "Work",
        "budget_nano" => 1_000_000_000
      }
    }

    assert %{
             "isError" => false,
             "structuredContent" => %{"work_order_id" => order_id, "root_item_id" => root_id}
           } = rpc_result(session, @path, "tools/call", create)

    member |> Ecto.Changeset.change(role: :viewer) |> Matara.Repo.update!()

    assert %{"isError" => true, "structuredContent" => %{"code" => "forbidden"}} =
             rpc_result(session, @path, "tools/call", create)

    assert %{
             "isError" => false,
             "structuredContent" => %{
               "work_order_id" => ^order_id,
               "root_item_id" => ^root_id,
               "state" => "in_handoff",
               "needs_you" => %{"root" => nil}
             }
           } =
             rpc_result(session, @path, "tools/call", %{
               "name" => "get_work_order",
               "arguments" => %{"work_order_id" => order_id}
             })
  end

  test "a token revoked while its call waits is refused", %{client: client} do
    %{id: token_id, token: token} = user_token(user(:member))
    session = client |> bearer(token) |> open_session(@path)
    [public_id] = Req.Request.get_header(session, "mcp-session-id")

    assert {:ok, {_, native_id}} =
             Phoenix.Token.verify(@endpoint, "customer MCP session", public_id)

    registry = Anubis.Server.Registry.registry_name(MataraWeb.CustomerMcp.Server)
    assert {:ok, pid} = Anubis.Server.Registry.Local.lookup_session(registry, native_id)

    get_order = %{
      "name" => "get_work_order",
      "arguments" => %{"work_order_id" => to_string(Ids.new_work_order_id())}
    }

    :ok = :sys.suspend(pid)

    call =
      try do
        call = Task.async(fn -> rpc_result(session, @path, "tools/call", get_order) end)
        wait_for_request(pid)
        Matara.Repo.delete!(Matara.Repo.get!(Matara.Access.AccessToken, token_id))
        call
      after
        :ok = :sys.resume(pid)
      end

    assert %{"isError" => true, "structuredContent" => %{"code" => "unauthenticated"}} =
             Task.await(call)
  end

  test "an encoded customer path uses the same endpoint pipeline", %{client: client} do
    {_, token} = owner_fixture()
    path = "/%6Dcp"
    session = client |> bearer(token) |> open_session(path)

    assert %{"tools" => [_ | _]} = rpc_result(session, path, "tools/list")
    assert %{status: 405} = Req.head!(session, url: path)
  end

  test "oversized integer amounts give correlated tool input errors", %{client: client} do
    {_, token} = owner_fixture()
    session = client |> bearer(token) |> open_session(@path)
    order = to_string(Ids.new_work_order_id())
    oversized = String.duplicate("9", 1_024)

    for {delta, code} <- [
          {oversized, "invalid_input"},
          {"-" <> oversized, "invalid_input"},
          {"9223372036854775808", "invalid_input"},
          {"9223372036854775807", "not_found"},
          {"-9223372036854775808", "not_found"}
        ] do
      body = """
      {"jsonrpc":"2.0","id":"amount","method":"tools/call","params":{
        "name":"add_budget","arguments":{"work_order_id":"#{order}","delta_nano":#{delta}}
      }}
      """

      assert %{
               status: 200,
               body: %{
                 "id" => "amount",
                 "result" => %{
                   "isError" => true,
                   "structuredContent" => %{"code" => ^code} = error
                 }
               }
             } = post_body(session, body, "application/json")

      if code == "invalid_input", do: assert(%{"delta_nano" => [_]} = error["fields"])
    end
  end

  defp wait_for_request(pid, attempts \\ 200)

  defp wait_for_request(_pid, 0),
    do: flunk("The POST request did not reach the suspended MCP session")

  defp wait_for_request(pid, attempts) do
    {:messages, messages} = Process.info(pid, :messages)

    if !Enum.any?(
         messages,
         &match?({:"$gen_call", _, {:mcp_request, %{"method" => "tools/call"}, _}}, &1)
       ) do
      Process.sleep(10)
      wait_for_request(pid, attempts - 1)
    end
  end

  defp post_body(client, body, accept) do
    Req.post!(client,
      url: @path,
      body: body,
      headers: [{"accept", accept}, {"content-type", "application/json"}]
    )
  end

  defp runner_fixture(owner, token) do
    %{"id" => floor} =
      resource(token, :post, "/floors", %{"name" => "Runner MCP Transport Floor"})

    [%{"id" => revision}] = resource(token, :get, "/floors/#{floor}/revisions")
    [%{"id" => group}] = resource(token, :get, "/revisions/#{revision}/groups")

    %{"id" => station} =
      resource(token, :post, "/revisions/#{revision}/stations", %{
        "group_id" => group,
        "name" => "lead",
        "prompt" => "Do the work."
      })

    resource(token, :patch, "/groups/#{group}", %{"root_station_id" => station})

    %{"id" => order, "root_item_id" => item} =
      resource(token, :post, "/orders", %{
        "floor_id" => floor,
        "title" => "Runner session fixture",
        "request" => "Do the work.",
        "budget_nano" => 1_000_000_000
      })

    %{"token" => runner_token} =
      runtime_resource(runtime_fixture(owner), :post, "/items/#{item}/runner-token", %{"run" => 1})

    {runner_token, "/worker/v1/mcp", order, item}
  end

  defp bearer(client, token),
    do: Req.merge(client, headers: [{"authorization", "Bearer #{token}"}])

  defp initialize(client, path, protocol) do
    rpc(client, path, "initialize", %{
      "protocolVersion" => protocol,
      "capabilities" => %{},
      "clientInfo" => %{"name" => "user-transport-test", "version" => "1"}
    })
  end

  defp open_session(client, path, protocol \\ @protocol) do
    response = initialize(client, path, protocol)
    assert response.status == 200, "MCP initialize at #{path} returned HTTP #{response.status}"

    assert %{
             "jsonrpc" => "2.0",
             "id" => 1,
             "result" => %{
               "protocolVersion" => ^protocol,
               "capabilities" => %{"tools" => _} = caps
             }
           } = response.body

    assert map_size(caps) == 1
    assert [session_id] = Req.Response.get_header(response, "mcp-session-id")
    assert session_id != ""
    session = session_headers(client, session_id, protocol)
    assert %{status: 202, body: ""} = rpc(session, path, "notifications/initialized")
    session
  end

  defp session_headers(client, session_id, protocol) do
    Req.merge(client,
      headers: [{"mcp-session-id", session_id}, {"mcp-protocol-version", protocol}]
    )
  end

  defp rpc_result(client, path, method, params \\ %{}) do
    assert %{
             status: 200,
             body: %{"jsonrpc" => "2.0", "id" => 1, "result" => result}
           } = rpc(client, path, method, params)

    result
  end

  defp rpc(client, path, method, params \\ %{}) do
    message = %{"jsonrpc" => "2.0", "method" => method, "params" => params}

    message =
      if method == "notifications/initialized", do: message, else: Map.put(message, "id", 1)

    Req.post!(client, url: path, json: message, headers: [{"accept", "application/json"}])
  end
end
