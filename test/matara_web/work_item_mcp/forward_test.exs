defmodule MataraWeb.WorkItemMcp.ForwardTest do
  use MataraWeb.ConnCase, async: false

  import Matara.AcceptanceFixtures

  alias Matara.CrossContext
  alias Matara.Work

  @secret "Bearer crm-fixture-credential"
  @protocol "2025-11-25"
  @session "crm-fixture-session"

  setup tags do
    test = self()
    subscribers = Matara.WorkSubscribers.start()

    upstream =
      start_server(:crm_upstream, {__MODULE__, test}, http_options: [compress: false])

    upstream_path = Map.get(tags, :upstream_path, "/mcp%2Fraw")
    {user, owner} = owner_fixture()
    %{"id" => floor} = resource(owner, :post, "/floors", %{"name" => "CRM fixture"})
    [%{"id" => revision}] = resource(owner, :get, "/floors/#{floor}/revisions")
    [%{"id" => group}] = resource(owner, :get, "/revisions/#{revision}/station-groups")
    stations = "/revisions/#{revision}/stations"
    secret_path = "/floors/#{floor}/secrets/crm-token"
    resource(owner, :put, secret_path, %{"value" => @secret})

    attrs = %{
      "group_id" => group,
      "prompt" => "Look up the CRM record.",
      "profiles" => [
        %{
          "name" => "default",
          "harness" => "codex",
          "model" => "gpt-6.2-sol",
          "when" => "Default",
          "recommended" => true
        }
      ]
    }

    %{"id" => lead} =
      resource(
        owner,
        :post,
        stations,
        Map.merge(attrs, %{
          "name" => "sales",
          "mcp_servers" => [
            %{
              "name" => "crm",
              "url" => upstream <> upstream_path <> "?tenant=a+b&flag&repeat=%2f",
              "headers" => %{
                "Authorization" => %{"secret" => "crm-token"},
                "X-Tenant" => "acme"
              }
            }
          ]
        })
      )

    resource(owner, :post, stations, Map.put(attrs, "name", "peer"))
    resource(owner, :patch, "/station-groups/#{group}", %{"root_station_id" => lead})

    %{"root_item_id" => id, "id" => order} =
      resource(owner, :post, "/orders", %{
        "floor_id" => floor,
        "title" => "CRM fixture",
        "request" => "Perform a lookup.",
        "budget_nano" => 1_000_000_000
      })

    runtime = runtime_fixture(user)
    runner = runtime_resource(runtime, :post, "/items/#{id}/runner-token", %{"run" => 1})["token"]

    %{
      path: "/work_items/#{id}/mcp/crm",
      id: id,
      runner: runner,
      runtime: runtime,
      owner: owner,
      order: order,
      secret_path: secret_path,
      subscribers: subscribers
    }
  end

  test "only the assigned runner can forward to its declared server", ctx do
    assert response(proxy("invalid", :post, ctx.path, "not JSON"), 401)
    assert response(proxy(ctx.owner, :get, ctx.path), 403)
    assert response(proxy(ctx.runtime, :get, ctx.path), 403)
    assert response(proxy(ctx.runner, :get, ctx.path <> "-unknown"), 404)

    assert response(
             proxy(ctx.runner, :get, String.replace(ctx.path, ctx.id, Ecto.UUID.generate())),
             403
           )

    {:ok, scope} = CrossContext.authenticate_token(ctx.runner)

    {:ok, %{id: peer}} =
      Work.create_child(scope, ctx.id, %{
        "supplier" => "peer",
        "title" => "Peer",
        "request" => "Handle the peer item.",
        "acceptance" => "Done",
        "budget_nano" => 1
      })

    peer = to_string(peer)

    peer_token =
      runtime_resource(ctx.runtime, :post, "/items/#{peer}/runner-token", %{"run" => 1})["token"]

    peer_path = "/work_items/#{peer}/mcp/crm"

    for method <- [:get, :post, :delete] do
      assert response(proxy(ctx.runner, method, peer_path), 403)
    end

    assert response(proxy(peer_token, :get, ctx.path), 403)
    assert response(proxy(peer_token, :get, peer_path), 404)

    conn = proxy(ctx.runner, :head, ctx.path)
    assert response(conn, 405) == ""
    assert get_resp_header(conn, "allow") == ["GET, POST, DELETE"]
    refute_received {:upstream, _, _, _, _, _}
  end

  test "forwards raw bytes, raw target queries and session headers with declared credentials",
       ctx do
    body = <<"{not JSON", 255, 0>>
    query = "repeat=%2F&flag&val=+%20&&literal=%"

    conn =
      proxy(ctx.runner, :post, ctx.path <> "?" <> query, body, [
        {"x-tenant", "caller"},
        {"connection", "x-drop, X-Tenant"},
        {"x-drop", "private"}
      ])

    assert response(conn, 202) == ""
    assert get_resp_header(conn, "mcp-session-id") == [@session]
    assert get_resp_header(conn, "x-upstream-hop") == []

    assert_received {:upstream, "POST", "/mcp%2Fraw", "tenant=a+b&flag&repeat=%2f&" <> ^query,
                     ^body, %{credentials: true, tenant: ["acme"], dropped: []}}

    conn =
      proxy(ctx.runner, :delete, ctx.path, "", [
        {"mcp-session-id", @session},
        {"mcp-protocol-version", @protocol}
      ])

    assert response(conn, 204) == ""

    assert_received {:upstream, "DELETE", "/mcp%2Fraw", _, "",
                     %{credentials: true, session: [@session], protocol: [@protocol]}}
  end

  @tag upstream_path: "/api%2F.%2e%2fmcp"
  test "refuses dot segments in the configured upstream path without dispatching", ctx do
    assert %{"errors" => %{"detail" => detail}} =
             ctx.runner |> proxy(:get, ctx.path) |> json_response(400)

    assert detail == "Dot segments are not allowed in the forwarding path. No request was sent."
    refute_received {:upstream, _, _, _, _, _}
  end

  test "sends idle SSE headers and each event over HTTP before the next event is released", ctx do
    origin = start_server(:crm_proxy, @endpoint)

    stream =
      Req.get!(origin <> ctx.path,
        headers: [authorization: "Bearer #{ctx.runner}", "accept-encoding": "deflate"],
        into: :self,
        retry: false,
        raw: true
      )

    assert stream.status == 200
    assert Req.Response.get_header(stream, "content-type") == ["text/event-stream"]
    assert Req.Response.get_header(stream, "content-encoding") == []
    assert Req.Response.get_header(stream, "cache-control") == ["private"]
    assert Req.Response.get_header(stream, "mcp-session-id") == [@session]
    assert_receive {:stream_waiting, upstream}, 1_000

    send(upstream, :first)
    assert receive_chunk(stream) == [data: "data: first\n\n"]
    send(upstream, :second)
    assert receive_chunk(stream) == [data: "data: second\n\n"]
    assert receive_chunk(stream) == [:done]
  end

  test "closes the idle upstream when the HTTP client disconnects", ctx do
    client = open_stream(ctx, "cancel=yes", false)

    try do
      assert {:ok, "HTTP/1.1 200 " <> _} = :gen_tcp.recv(client, 0, 1_000)
      assert_receive :waiting_for_disconnect, 1_000
      :ok = :gen_tcp.send(client, ["GET ", ctx.path, " HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n"])
    after
      :gen_tcp.close(client)
    end

    assert_receive {:upstream_disconnect, {:error, :closed}}, 2_000
  end

  test "aborts the downstream HTTP exchange when its upstream stream fails", ctx do
    client = open_stream(ctx, "truncate=yes")

    try do
      wire = read_to_close(client, "")
      assert wire =~ "HTTP/1.1 200 "
      assert wire =~ "data: first\n\n"
      refute wire =~ "\r\n0\r\n\r\n"
    after
      :gen_tcp.close(client)
    end
  end

  test "resets the HTTP/2 stream when its upstream response is truncated", ctx do
    origin = start_server(:crm_proxy, @endpoint)
    port = URI.parse(origin).port

    {:ok, client} =
      Mint.HTTP.connect(:http, "127.0.0.1", port, protocols: [:http2], mode: :passive)

    try do
      {:ok, client, ref} =
        Mint.HTTP.request(
          client,
          "GET",
          ctx.path <> "?truncate=yes",
          [{"authorization", "Bearer #{ctx.runner}"}],
          nil
        )

      events = http2_response(client, ref, [])

      assert {:status, ref, 200} in events
      assert {:data, ref, "data: first\n\n"} in events

      assert Enum.any?(
               events,
               &match?(
                 {:error, ^ref,
                  %Mint.HTTPError{reason: {:server_closed_request, :internal_error}}},
                 &1
               )
             )

      refute {:done, ref} in events
    after
      Mint.HTTP.close(client)
    end
  end

  test "preserves upstream refusals without changing Work Order History", ctx do
    history = resource(ctx.owner, :get, "/orders/#{ctx.order}/history")

    conn =
      proxy(ctx.runner, :get, ctx.path <> "?refuse=yes", "", [
        {"x-private", "caller-header-marker"}
      ])

    assert response(conn, 401) == "CRM denied access"
    assert get_resp_header(conn, "www-authenticate") == ["Bearer realm=\"crm\""]
    assert get_resp_header(conn, "x-upstream-hop") == []

    assert resource(ctx.owner, :get, "/orders/#{ctx.order}/history") == history
  end

  test "reports a secret deleted after submission without contacting CRM", ctx do
    resource(ctx.owner, :delete, ctx.secret_path)
    body = ctx.runner |> proxy(:post, ctx.path, "not JSON") |> json_response(409)

    assert body == %{
             "errors" => %{
               "detail" =>
                 "MCP server crm requires Floor secret crm-token, which is not set. No request was sent."
             }
           }

    refute_received {:upstream, _, _, _, _, _}
  end

  test "does not follow redirects or replay a request after an upstream disconnect", ctx do
    conn = proxy(ctx.runner, :get, ctx.path <> "?redirect=yes")
    assert response(conn, 307) == ""
    assert get_resp_header(conn, "location") == ["/must-not-follow"]
    assert_received {:upstream, "GET", "/mcp%2Fraw", _, "", _}
    refute_received {:upstream, _, "/must-not-follow", _, _, _}

    conn = proxy(ctx.runner, :post, ctx.path <> "?disconnect=yes", "attempt once")

    assert json_response(conn, 502) == %{
             "errors" => %{
               "detail" =>
                 "The MCP upstream connection broke after dispatch. The call may have run."
             }
           }

    assert_received {:upstream, "POST", "/mcp%2Fraw", _, "attempt once", _}
    refute_received {:upstream, _, _, _, _, _}
  end

  test "preserves an early upstream HTTP error while the request body is still being written",
       ctx do
    body = :binary.copy("x", 7_000_000)
    conn = proxy(ctx.runner, :post, ctx.path <> "?refuse-upload=yes", body)
    assert response(conn, 413) == "CRM refused the upload"
    assert_received :upstream_refused_upload
  end

  test "reports a broken write as possibly sent when the upstream resets during upload", ctx do
    body = :binary.copy("x", 7_000_000)
    conn = proxy(ctx.runner, :post, ctx.path <> "?reset-upload=yes", body)

    assert json_response(conn, 502) == %{
             "errors" => %{
               "detail" =>
                 "The MCP upstream connection broke after dispatch. The call may have run."
             }
           }

    assert_received :upstream_reset_upload
    refute_receive :upstream_reset_upload, 100
  end

  test "rejects ambiguous upstream framing before emitting final headers", ctx do
    conn = proxy(ctx.runner, :get, ctx.path <> "?ambiguous=yes")

    assert json_response(conn, 502) == %{
             "errors" => %{
               "detail" =>
                 "The MCP upstream connection broke after dispatch. The call may have run."
             }
           }
  end

  test "reports when the upstream connection could not be established", ctx do
    stop_supervised!(:crm_upstream)

    conn = proxy(ctx.runner, :post, ctx.path, "attempt once")

    assert json_response(conn, 502) == %{
             "errors" => %{"detail" => "MCP upstream setup failed. No request was sent."}
           }

    refute_received {:upstream, _, _, _, _, _}
  end

  test "downstream disconnect closes an upstream still waiting to send headers", ctx do
    client = open_stream(ctx, "silent=yes")
    assert_receive :waiting_for_disconnect, 2_000
    :gen_tcp.close(client)

    assert_receive {:upstream_disconnect, {:error, :closed}}, 2_000
  end

  test "cancelling the Work Item closes a silent upstream and prevents further dispatch", ctx do
    client = open_stream(ctx, "silent=yes")

    try do
      assert_receive :waiting_for_disconnect, 2_000
      resource(ctx.owner, :post, "/items/#{ctx.id}/actions/cancel", %{})
      Matara.WorkSubscribers.settle(ctx.subscribers)

      assert_receive {:upstream_disconnect, {:error, :closed}}, 2_000
      assert [headers, body] = String.split(read_to_close(client, ""), "\r\n\r\n", parts: 2)
      assert headers =~ "HTTP/1.1 409 "

      assert JSON.decode!(body) == %{
               "errors" => %{
                 "detail" => "The Work Item ended after dispatch. The call may have run."
               }
             }
    after
      :gen_tcp.close(client)
    end

    assert response(proxy(ctx.runner, :post, ctx.path, "too late"), 409)
    assert_received {:upstream, "GET", _, _, "", _}
    refute_received {:upstream, _, _, _, _, _}
  end

  test "accepting a returned Work Item aborts an already-started stream", ctx do
    {:ok, scope} = CrossContext.authenticate_token(ctx.runner)
    {:ok, _} = Work.act(scope, ctx.id, "commit", %{"understanding" => "Ready"})
    client = open_stream(ctx, "cancel=yes")

    try do
      assert {:ok, "HTTP/1.1 200 " <> _} = :gen_tcp.recv(client, 0, 2_000)
      assert_receive :waiting_for_disconnect, 2_000
      {:ok, _} = Work.act(scope, ctx.id, "return", %{"result" => "Done"})
      resource(ctx.owner, :post, "/items/#{ctx.id}/actions/accept", %{})
      Matara.WorkSubscribers.settle(ctx.subscribers)

      assert_receive {:upstream_disconnect, {:error, :closed}}, 2_000
      refute read_to_close(client, "") =~ "0\r\n\r\n"
    after
      :gen_tcp.close(client)
    end
  end

  test "streams plain JSON using only Content-Length before the upstream finishes", ctx do
    assert_json_stream(ctx, 0)
  end

  @tag :slow
  test "waits more than 15 seconds for both upstream headers and the rest of the body", ctx do
    assert_json_stream(ctx, 15_500)
  end

  defp assert_json_stream(ctx, pause) do
    client = open_stream(ctx, "json=yes")

    try do
      assert_receive {:json_waiting, upstream}, 2_000
      assert {:error, :timeout} = :gen_tcp.recv(client, 0, pause)
      send(upstream, :headers)
      headers = read_json_prefix(client, "")
      assert headers =~ "HTTP/1.1 200 "
      assert headers =~ "content-type: application/json"

      assert Enum.filter(
               String.split(headers, "\r\n"),
               &String.starts_with?(&1, "content-length:")
             ) == ["content-length: 17"]

      refute headers =~ ~r/^transfer-encoding:/mi

      assert {:error, :timeout} = :gen_tcp.recv(client, 0, pause)
      send(upstream, :finish)
      assert read_to_close(client, "") == ~s("done"})
    after
      :gen_tcp.close(client)
    end
  end

  def init(test), do: test

  def call(%{query_string: query} = conn, test) do
    case List.last(String.split(query, "&")) do
      "refuse-upload=yes" ->
        send(test, :upstream_refused_upload)
        socket = socket(conn)

        :ok =
          ThousandIsland.Socket.send(
            socket,
            "HTTP/1.1 413 Content Too Large\r\nContent-Length: 22\r\n\r\nCRM refused the upload"
          )

        ref = Process.monitor(test)

        receive do
          {:DOWN, ^ref, :process, ^test, _reason} -> :ok
        after
          4_000 -> :ok
        end

        ThousandIsland.Socket.close(socket)
        %{conn | state: :sent}

      "reset-upload=yes" ->
        send(test, :upstream_reset_upload)
        socket = socket(conn)
        :ok = ThousandIsland.Socket.setopts(socket, linger: {true, 0})
        :ok = ThousandIsland.Socket.close(socket)
        %{conn | state: :sent}

      "ambiguous=yes" ->
        socket = socket(conn)

        :ok =
          ThousandIsland.Socket.send(
            socket,
            "HTTP/1.1 200 OK\r\nContent-Length: 0\r\nTransfer-Encoding: chunked\r\n\r\n0\r\n\r\n"
          )

        :ok = ThousandIsland.Socket.close(socket)
        %{conn | state: :sent}

      _ ->
        respond_to_fixture(conn, test)
    end
  end

  defp respond_to_fixture(conn, test) do
    {:ok, body, conn} = read_body(conn)

    actual = %{
      credentials: get_req_header(conn, "authorization") == [@secret],
      tenant: get_req_header(conn, "x-tenant"),
      dropped: get_req_header(conn, "x-drop"),
      session: get_req_header(conn, "mcp-session-id"),
      protocol: get_req_header(conn, "mcp-protocol-version")
    }

    send(test, {:upstream, conn.method, conn.request_path, conn.query_string, body, actual})

    conn =
      conn
      |> put_resp_header("mcp-session-id", @session)
      |> put_resp_header("connection", "x-upstream-hop")
      |> put_resp_header("x-upstream-hop", "fixture")

    cond do
      not actual.credentials ->
        send_resp(conn, 403, "Unexpected upstream credential")

      String.ends_with?(conn.query_string, "refuse=yes") ->
        conn
        |> put_resp_header("www-authenticate", ~s(Bearer realm="crm"))
        |> send_resp(401, "CRM denied access")

      String.ends_with?(conn.query_string, "redirect=yes") ->
        conn |> put_resp_header("location", "/must-not-follow") |> send_resp(307, "")

      String.ends_with?(conn.query_string, "disconnect=yes") ->
        ThousandIsland.Socket.close(socket(conn))
        send_resp(conn, 200, "")

      String.ends_with?(conn.query_string, "truncate=yes") ->
        conn = conn |> put_resp_header("content-type", "text/event-stream") |> send_chunked(200)
        {:ok, conn} = chunk(conn, "data: first\n\n")
        ThousandIsland.Socket.close(socket(conn))
        conn

      String.ends_with?(conn.query_string, "cancel=yes") ->
        conn = conn |> put_resp_header("content-type", "text/event-stream") |> send_chunked(200)
        send(test, :waiting_for_disconnect)
        send(test, {:upstream_disconnect, ThousandIsland.Socket.recv(socket(conn), 0, 4_000)})
        conn

      String.ends_with?(conn.query_string, "silent=yes") ->
        send(test, :waiting_for_disconnect)
        send(test, {:upstream_disconnect, ThousandIsland.Socket.recv(socket(conn), 0, 4_000)})
        %{conn | state: :sent}

      String.ends_with?(conn.query_string, "json=yes") ->
        send(test, {:json_waiting, self()})
        assert_receive :headers, 20_000

        conn =
          conn
          |> put_resp_header("content-type", "application/json")
          |> put_resp_header("content-length", "17")
          |> send_chunked(200)

        {:ok, conn} = chunk(conn, ~s({"result":))
        assert_receive :finish, 20_000
        {:ok, conn} = chunk(conn, ~s("done"}))
        conn

      conn.method == "POST" ->
        send_resp(conn, 202, "")

      conn.method == "DELETE" ->
        send_resp(conn, 204, "")

      true ->
        stream_events(conn, test)
    end
  end

  defp socket(%{adapter: {Bandit.Adapter, %{transport: %{socket: socket}}}}), do: socket

  defp stream_events(conn, test) do
    conn =
      conn
      |> put_resp_header("content-type", "text/event-stream")
      |> put_resp_header("cache-control", "private")
      |> send_chunked(200)

    send(test, {:stream_waiting, self()})

    for step <- [:first, :second], reduce: conn do
      conn ->
        receive do
          ^step ->
            {:ok, conn} = chunk(conn, "data: #{step}\n\n")
            conn
        after
          5_000 -> conn
        end
    end
  end

  defp start_server(id, plug, options \\ []) do
    options = [plug: plug, ip: {127, 0, 0, 1}, port: 0, startup_log: false] ++ options
    server = start_supervised!({Bandit, options}, id: id)
    {:ok, {_ip, port}} = ThousandIsland.listener_info(server)
    "http://127.0.0.1:#{port}"
  end

  defp open_stream(ctx, query, close? \\ true) do
    origin = start_server(:crm_proxy, @endpoint)
    port = URI.parse(origin).port
    {:ok, client} = :gen_tcp.connect({127, 0, 0, 1}, port, [:binary, active: false])

    :ok =
      :gen_tcp.send(client, [
        "GET ",
        ctx.path,
        "?",
        query,
        " HTTP/1.1\r\n",
        "Host: 127.0.0.1\r\nAuthorization: Bearer ",
        ctx.runner,
        if(close?, do: "\r\nConnection: close\r\n\r\n", else: "\r\n\r\n")
      ])

    client
  end

  defp read_json_prefix(client, data) do
    assert {:ok, chunk} = :gen_tcp.recv(client, 0, 1_000)
    data = data <> chunk

    case String.split(data, "\r\n\r\n", parts: 2) do
      [headers, ~s({"result":)] -> headers
      _ -> read_json_prefix(client, data)
    end
  end

  defp read_to_close(client, data) do
    case :gen_tcp.recv(client, 0, 1_000) do
      {:ok, chunk} ->
        read_to_close(client, data <> chunk)

      {:error, :closed} ->
        data

      {:error, other} ->
        flunk("Expected upstream truncation to close HTTP/1, got #{inspect(other)}")
    end
  end

  defp http2_response(client, ref, acc) do
    assert {:ok, client, events} = Mint.HTTP.recv(client, 0, 1_000)
    acc = acc ++ events

    if Enum.any?(events, &match?({:done, ^ref}, &1)) or
         Enum.any?(events, &match?({:error, ^ref, _}, &1)) do
      acc
    else
      http2_response(client, ref, acc)
    end
  end

  defp proxy(token, method, path, body \\ "", headers \\ []) do
    conn =
      build_conn()
      |> put_req_header("authorization", "Bearer #{token}")
      |> put_req_header("content-type", "application/json")

    conn =
      Enum.reduce(headers, conn, fn {name, value}, acc -> put_req_header(acc, name, value) end)

    dispatch(conn, @endpoint, method, path, body)
  end

  defp receive_chunk(stream) do
    receive do
      chunk ->
        case Req.parse_message(stream, chunk) do
          {:ok, parts} -> parts
          :unknown -> receive_chunk(stream)
        end
    after
      1_000 -> flunk("Expected the next streamed frame")
    end
  end
end
