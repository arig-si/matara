defmodule MataraWeb.WorkItemMcp.ScopeRefreshTest do
  use MataraWeb.ConnCase, async: false

  import Matara.AcceptanceFixtures,
    only: [
      owner_fixture: 0,
      resource: 3,
      resource: 4,
      runtime_fixture: 1,
      runtime_resource: 4
    ]

  alias Anubis.Server.Frame
  alias Matara.Accounts
  alias Matara.CrossContext
  alias MataraWeb.WorkItemMcp.Server

  @protocol "2025-11-25"

  setup do
    {user, owner} = owner_fixture()
    %{"id" => floor} = resource(owner, :post, "/floors", %{"name" => "Scope refresh"})
    [%{"id" => revision}] = resource(owner, :get, "/floors/#{floor}/revisions")
    [%{"id" => group}] = resource(owner, :get, "/revisions/#{revision}/station-groups")
    attrs = %{"group_id" => group, "prompt" => "Do the work.", "name" => "lead"}
    %{"id" => lead} = resource(owner, :post, "/revisions/#{revision}/stations", attrs)
    resource(owner, :patch, "/station-groups/#{group}", %{"root_station_id" => lead})

    %{"root_work_item_id" => item} =
      resource(owner, :post, "/orders", %{
        "floor_id" => floor,
        "title" => "Scope refresh",
        "request" => "Deliver the change.",
        "budget_nano" => 1_000_000_000
      })

    runtime = runtime_fixture(user)

    runner =
      runtime_resource(runtime, :post, "/items/#{item}/runner-token", %{"run" => 1})["token"]

    {:ok, scope} = CrossContext.authenticate_token(runner)

    %{item: item, runner: runner, scope: scope, owner: Accounts.scope_for_user(user)}
  end

  test "an open session refuses the next tool call after its runner token is revoked", ctx do
    path = "/worker/v1/mcp"
    client = %{"name" => "scope-refresh", "version" => "1"}
    init = %{"protocolVersion" => @protocol, "capabilities" => %{}, "clientInfo" => client}
    initialized = rpc(mcp_conn(ctx.runner), path, "initialize", init)
    assert [session] = get_resp_header(initialized, "mcp-session-id")

    conn =
      ctx.runner
      |> mcp_conn()
      |> put_req_header("mcp-session-id", session)
      |> put_req_header("mcp-protocol-version", @protocol)

    assert response(rpc(conn, path, "notifications/initialized", %{}), 202) == ""
    params = ~s({"name":"work_item","arguments":{}})

    assert %{"result" => %{"isError" => false}} =
             json_response(rpc(conn, path, "tools/call", params), 200)

    assert {:ok, _token} = CrossContext.revoke_token(ctx.owner, ctx.scope.token_id)

    assert response(rpc(conn, path, "tools/call", params), 401)
  end

  test "a tool call with a kept scope whose runner token is revoked answers unauthenticated",
       ctx do
    frame = Frame.new(%{current_scope: ctx.scope})
    assert {:reply, %{isError: false}, _frame} = Server.handle_tool_call("work_item", %{}, frame)

    assert {:ok, _token} = CrossContext.revoke_token(ctx.owner, ctx.scope.token_id)

    assert {:reply, %{isError: true, content: [%{"text" => "Authentication required."}]}, _frame} =
             Server.handle_tool_call("work_item", %{}, frame)
  end

  defp mcp_conn(token) do
    build_conn()
    |> put_req_header("authorization", "Bearer #{token}")
    |> put_req_header("accept", "application/json")
    |> put_req_header("content-type", "application/json")
  end

  defp rpc(conn, path, method, params) do
    params = if is_binary(params), do: params, else: JSON.encode!(params)
    id = if method == "notifications/initialized", do: "", else: ~s("id":1,)
    body = ~s({#{id}"jsonrpc":"2.0","method":"#{method}","params":#{params}})
    post(conn, path, body)
  end
end
