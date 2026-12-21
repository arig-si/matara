defmodule MataraWeb.WorkItemMcp.TransportTest do
  use MataraWeb.ConnCase, async: false

  import Matara.AcceptanceFixtures,
    only: [owner_fixture: 0, resource: 3, resource: 4, runtime_fixture: 1, runtime_resource: 4]

  @path "/worker/v1/mcp"
  @protocol "2025-11-25"

  setup do
    {user, owner} = owner_fixture()
    %{"id" => floor} = resource(owner, :post, "/floors", %{"name" => "Transport"})
    [%{"id" => revision}] = resource(owner, :get, "/floors/#{floor}/revisions")
    [%{"id" => group}] = resource(owner, :get, "/revisions/#{revision}/station-groups")
    attrs = %{"group_id" => group, "prompt" => "Do the work.", "name" => "lead"}
    %{"id" => lead} = resource(owner, :post, "/revisions/#{revision}/stations", attrs)
    resource(owner, :patch, "/station-groups/#{group}", %{"root_station_id" => lead})

    %{"root_work_item_id" => item} =
      resource(owner, :post, "/orders", %{
        "floor_id" => floor,
        "title" => "Transport",
        "request" => "Deliver the change.",
        "budget_nano" => 1_000_000_000
      })

    token =
      user
      |> runtime_fixture()
      |> runtime_resource(:post, "/items/#{item}/runner-token", %{"run" => 1})
      |> Map.fetch!("token")

    %{conn: open_session(token)}
  end

  test "refuses a foreign Origin with a JSON-RPC error", %{conn: conn} do
    conn = conn |> put_req_header("origin", "https://example.com") |> rpc("tools/list", "{}")

    assert %{"error" => %{"code" => -32_600, "message" => _}} = json_response(conn, 403)
  end

  test "refuses a session id it did not issue", %{conn: conn} do
    conn = conn |> put_req_header("mcp-session-id", "forged") |> rpc("tools/list", "{}")

    assert %{"error" => %{"code" => -32_600}} = json_response(conn, 404)
  end

  test "refuses a body that is not JSON", %{conn: conn} do
    conn = post(conn, @path, "{")

    assert %{"error" => %{"code" => -32_700}} = json_response(conn, 400)
  end

  test "refuses a body that is not a JSON-RPC message object", %{conn: conn} do
    conn = post(conn, @path, "[]")

    assert %{"error" => %{"code" => -32_600}} = json_response(conn, 400)
  end

  test "Anubis refuses arguments that do not fit the schema", %{conn: conn} do
    for arguments <- [
          ~s({"work_item_id":"bad","amount_nano":1}),
          ~s({"work_item_id":"wi_01h2xcejqtf2nbrexx3vqjhp41","amount_nano":0.5}),
          ~s({"work_item_id":"wi_01h2xcejqtf2nbrexx3vqjhp41","amount_nano":99999999999999999999})
        ] do
      conn = rpc(conn, "tools/call", ~s({"name":"add_budget","arguments":#{arguments}}))

      assert %{"error" => %{"code" => -32_602}} = json_response(conn, 200)
    end
  end

  defp open_session(token) do
    conn =
      build_conn()
      |> put_req_header("authorization", "Bearer #{token}")
      |> put_req_header("accept", "application/json")
      |> put_req_header("content-type", "application/json")

    client = %{"name" => "transport", "version" => "1"}
    init = %{"protocolVersion" => @protocol, "capabilities" => %{}, "clientInfo" => client}
    initialized = rpc(conn, "initialize", JSON.encode!(init))
    [session] = get_resp_header(initialized, "mcp-session-id")

    conn =
      conn
      |> put_req_header("mcp-session-id", session)
      |> put_req_header("mcp-protocol-version", @protocol)

    post(conn, @path, ~s({"jsonrpc":"2.0","method":"notifications/initialized","params":{}}))
    conn
  end

  defp rpc(conn, method, params),
    do: post(conn, @path, ~s({"id":1,"jsonrpc":"2.0","method":"#{method}","params":#{params}}))
end
