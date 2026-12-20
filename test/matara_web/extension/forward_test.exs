defmodule MataraWeb.Extension.ForwardTest do
  use MataraWeb.ConnCase, async: false

  import Matara.AcceptanceFixtures

  @identifier "com.example.tickets"
  @station_data %{
    "queues" => ["billing", "returns"],
    "may" => %{"read" => true, "close" => false}
  }
  @reply <<"reply", 0, 255>>

  setup do
    upstream = start_server(:extension_upstream, {__MODULE__, self()})
    {user, owner} = owner_fixture()
    %{"id" => floor} = resource(owner, :post, "/floors", %{"name" => "Tickets"})
    [%{"id" => initial_revision}] = resource(owner, :get, "/floors/#{floor}/revisions")

    %{"id" => revision, "number" => 2} =
      resource(owner, :post, "/revisions/#{initial_revision}/fork")

    [%{"id" => group}] = resource(owner, :get, "/revisions/#{revision}/station-groups")

    %{"id" => station} =
      resource(owner, :post, "/revisions/#{revision}/stations", %{
        "group_id" => group,
        "name" => "clerk",
        "prompt" => "Read a ticket.",
        "extensions" => %{@identifier => @station_data},
        "profiles" => [
          %{
            "name" => "default",
            "harness" => "codex",
            "model" => "gpt-6.2-sol",
            "when" => "Default",
            "recommended" => true
          }
        ]
      })

    resource(owner, :patch, "/station-groups/#{group}", %{"root_station_id" => station})
    address = "http://127.0.0.1:#{upstream}/api/"
    registry = "/extensions/#{@identifier}"
    resource(owner, :put, registry, %{"address" => address})

    %{"id" => order, "root_work_item_id" => item} =
      resource(owner, :post, "/orders", %{
        "floor_id" => floor,
        "revision_id" => revision,
        "title" => "Read a ticket",
        "request" => "Read a ticket.",
        "budget_nano" => 1_000_000_000
      })

    runtime = runtime_fixture(user)

    %{"token" => runner} =
      runtime_resource(runtime, :post, "/items/#{item}/runner-token", %{"run" => 1})

    %{"key" => key} = resource(owner, :put, registry, %{"address" => address})

    context = %{
      "floor_id" => floor,
      "floor_name" => "Tickets",
      "revision_id" => revision,
      "revision_number" => 2,
      "station_id" => station,
      "station_name" => "clerk",
      "work_order_id" => uuid(order),
      "work_item_id" => uuid(item),
      "run" => 1
    }

    %{
      owner: owner,
      runner: runner,
      runtime: runtime,
      item: item,
      key_digest: digest(key),
      order: order,
      registry: registry,
      context: context,
      path: "/work_items/#{item}/extensions/#{@identifier}"
    }
  end

  test "forwards a custom method, encoded target and opaque body with current trusted headers",
       ctx do
    body = <<"{invalid JSON", 255, 0>>
    query = "x=%2f&x=2&literal=%&q=?/../%2E"
    proxy = start_server(:extension_proxy, @endpoint)

    response =
      raw_request(proxy, ctx.runner, "PROPFIND", ctx.path <> "//a%2Fb/%2Efile/...?" <> query, [
        "Content-Type: application/json\r\n",
        "Content-Length: #{byte_size(body)}\r\n",
        "Connection: close, X-Drop, X-Matara-Context\r\n",
        "X-Matara-Extension-Key: caller\r\n",
        "X-matara-extension-key: caller again\r\n",
        "x-matara-context: caller\r\n",
        "x-matara-station-data: caller\r\n",
        "x-drop: caller\r\n",
        "x-ordinary: caller\r\n\r\n",
        body
      ])

    assert [response_headers, @reply] = :binary.split(response, "\r\n\r\n")
    assert response_headers =~ "HTTP/1.1 307"
    assert response_headers =~ "location: /elsewhere"
    assert response_headers =~ "set-cookie: a=1"
    assert response_headers =~ "set-cookie: b=2"
    refute response_headers =~ "x-upstream-hop"

    assert_receive {:upstream, "PROPFIND", "/api//a%2Fb/%2Efile/...", ^query, ^body, headers}
    assert credential_match?(headers, ctx.key_digest)
    assert decoded(headers, "x-matara-context") === ctx.context
    assert decoded(headers, "x-matara-station-data") == @station_data
    assert header(headers, "x-drop") == []
    assert header(headers, "x-ordinary") == ["caller"]
    refute_received {:upstream, _, _, _, _, _}
  end

  test "forwards the current Run and refuses a replaced token", ctx do
    proxy = start_server(:extension_proxy, @endpoint)
    path = ctx.path <> "/session?run=99"
    forged = Base.url_encode64(~s({"run":99}), padding: false)
    headers = ["X-Matara-Context: #{forged}\r\nConnection: close\r\n\r\n"]

    actual_path = "/items/#{ctx.item}/run/state"
    token_path = "/items/#{ctx.item}/runner-token"

    assert resource(ctx.owner, :get, "/items/#{ctx.item}")["actual"] == nil
    assert raw_request(proxy, ctx.runner, "GET", path, headers) =~ "HTTP/1.1 307"
    assert_receive {:upstream, "GET", "/api/session", "run=99", "", first}
    assert decoded(first, "x-matara-context") == ctx.context

    runtime_resource(ctx.runtime, :put, actual_path, %{"value" => "running", "run" => 1})
    %{"token" => replacement} = runtime_resource(ctx.runtime, :post, token_path, %{"run" => 2})

    assert raw_request(proxy, replacement, "GET", path, headers) =~ "HTTP/1.1 307"
    assert_receive {:upstream, "GET", "/api/session", "run=99", "", next}
    assert decoded(next, "x-matara-context") == %{ctx.context | "run" => 2}

    Oban.drain_queue(queue: :default, with_safety: false)

    assert raw_request(proxy, ctx.runner, "GET", path, headers) =~ "HTTP/1.1 401"
    refute_receive {:upstream, _, _, _, _, _}
  end

  test "refuses exact dot segments without dispatching", ctx do
    proxy = start_server(:extension_proxy, @endpoint)

    for suffix <-
          ~w(/. /../outside /a/./b /a/%2e/b /a/.%2E/b /a/%2e%2E/b /a%2F..%2fb /a%5c%2e%5Cb) do
      response =
        raw_request(proxy, ctx.runner, "GET", ctx.path <> suffix, ["Connection: close\r\n\r\n"])

      assert response =~ "HTTP/1.1 400", suffix

      assert response =~
               "Dot segments are not allowed in the forwarding path. No request was sent."
    end

    refute_received {:upstream, _, _, _, _, _}
  end

  test "routes a bare HEAD and preserves its advertised representation length", ctx do
    proxy = start_server(:extension_proxy, @endpoint)

    response =
      raw_request(proxy, ctx.runner, "HEAD", ctx.path <> "?", ["Connection: close\r\n\r\n"])

    assert [response_headers, ""] = :binary.split(response, "\r\n\r\n")
    assert response_headers =~ "HTTP/1.1 200"
    assert response_headers =~ "content-length: 123"
    assert_receive {:upstream, "HEAD", "/api/", "", "", headers}
    assert credential_match?(headers, ctx.key_digest)
  end

  test "applies the body cap to decoded chunked bodies, including the boundary", ctx do
    proxy = start_server(:extension_proxy, @endpoint)
    body = :binary.copy("a", 8_000_000)
    target = ctx.path <> "?measure"
    framing = "Connection: close\r\nTransfer-Encoding: chunked\r\n\r\n"

    accepted =
      raw_request(proxy, ctx.runner, "OPTIONS", target, [
        framing,
        Integer.to_string(byte_size(body), 16),
        "\r\n",
        body,
        "\r\n0\r\n\r\n"
      ])

    assert accepted =~ "HTTP/1.1 204"
    assert_receive {:upstream_body_size, 8_000_000}

    rejected =
      raw_request(proxy, ctx.runner, "OPTIONS", target, [
        framing,
        Integer.to_string(byte_size(body) + 1, 16),
        "\r\n",
        body,
        "b\r\n0\r\n\r\n"
      ])

    assert rejected =~ "HTTP/1.1 413"
    refute_received {:upstream_body_size, _}
  end

  test "rejects unsupported, invalid, undeclared and removed calls without dispatch", ctx do
    invalid_path = String.replace_suffix(ctx.path, @identifier, "Com.bad")
    undeclared_path = String.replace_suffix(ctx.path, @identifier, "com.unknown")

    assert response(proxy("invalid", :get, ctx.path), 401)
    assert response(proxy(ctx.owner, :get, ctx.path), 403)
    assert response(proxy(ctx.runner, :get, invalid_path), 404)
    assert response(proxy(ctx.runner, :connect, ctx.path), 405)

    upgrade_conn = put_req_header(build_conn(), "upgrade", "websocket")
    assert response(proxy(ctx.runner, :get, ctx.path, upgrade_conn), 405)

    assert %{"errors" => %{"detail" => detail}} =
             ctx.runner |> proxy(:get, undeclared_path) |> json_response(404)

    assert detail == "This Station does not declare Extension com.unknown. No request was sent."

    resource(ctx.owner, :delete, ctx.registry)

    assert %{"errors" => %{"detail" => detail}} =
             ctx.runner |> proxy(:get, ctx.path) |> json_response(409)

    assert detail == "Extension #{@identifier} is not registered. No request was sent."
    refute_received {:upstream, _, _, _, _, _}
  end

  test "refuses another Work Item's id for every method and suffix", ctx do
    %{"root_work_item_id" => other} =
      resource(ctx.owner, :post, "/orders", %{
        "floor_id" => ctx.context["floor_id"],
        "revision_id" => ctx.context["revision_id"],
        "title" => "Another ticket",
        "request" => "Read another ticket.",
        "budget_nano" => 1_000
      })

    path = String.replace(ctx.path, ctx.item, other)

    for method <- [:get, :post, :delete], suffix <- ["", "/tickets/1"] do
      assert response(proxy(ctx.runner, method, path <> suffix), 403)
    end

    refute_received {:upstream, _, _, _, _, _}
  end

  test "distinguishes call failure phases and leaves Work Order history alone", ctx do
    history_path = "/orders/#{ctx.order}/history"
    history = resource(ctx.owner, :get, history_path)

    assert %{"errors" => %{"detail" => detail}} =
             ctx.runner |> proxy(:get, ctx.path <> "?drop") |> json_response(502)

    assert detail ==
             "The Extension upstream connection broke after dispatch. The call may have run."

    assert_received :upstream_dropped
    refute_received :upstream_dropped

    {:ok, listener} = :gen_tcp.listen(0, ip: {127, 0, 0, 1})
    {:ok, port} = :inet.port(listener)
    :ok = :gen_tcp.close(listener)
    resource(ctx.owner, :put, ctx.registry, %{"address" => "http://127.0.0.1:#{port}"})

    assert %{"errors" => %{"detail" => detail}} =
             ctx.runner |> proxy(:get, ctx.path) |> json_response(502)

    assert detail == "Extension upstream setup failed. No request was sent."
    assert resource(ctx.owner, :get, history_path) == history
  end

  def init(test), do: test

  def call(
        %{query_string: "drop", adapter: {Bandit.Adapter, %{transport: %{socket: socket}}}} = conn,
        test
      ) do
    send(test, :upstream_dropped)
    :ok = ThousandIsland.Socket.close(socket)
    %{conn | state: :sent}
  end

  def call(%{query_string: "measure"} = conn, test) do
    {:ok, body, conn} = read_body(conn)
    send(test, {:upstream_body_size, byte_size(body)})
    send_resp(conn, 204, "")
  end

  def call(conn, test) do
    {:ok, body, conn} = read_body(conn)

    headers =
      Enum.map(conn.req_headers, fn
        {"authorization", _} -> {"authorization", :present}
        {"x-matara-extension-key", key} -> {"x-matara-extension-key", digest(key)}
        other -> other
      end)

    send(test, {:upstream, conn.method, conn.request_path, conn.query_string, body, headers})

    case conn.method do
      "HEAD" ->
        conn |> put_resp_header("content-length", "123") |> send_resp(200, "")

      _ ->
        conn
        |> prepend_resp_headers([
          {"location", "/elsewhere"},
          {"set-cookie", "a=1"},
          {"set-cookie", "b=2"},
          {"connection", "x-upstream-hop"},
          {"x-upstream-hop", "private"}
        ])
        |> send_resp(307, @reply)
    end
  end

  defp credential_match?(headers, key_digest) do
    header(headers, "authorization") == [] and
      header(headers, "x-matara-extension-key") == [key_digest]
  end

  defp digest(value), do: :crypto.hash(:sha256, value)

  defp uuid(id), do: id |> TypeID.from_string!() |> TypeID.uuid()

  defp decoded(headers, name) do
    with [encoded] <- header(headers, name),
         {:ok, json} <- Base.url_decode64(encoded, padding: false),
         {:ok, value} <- JSON.decode(json) do
      value
    end
  end

  defp header(headers, name), do: for({^name, value} <- headers, do: value)

  defp proxy(token, method, path, conn \\ build_conn()) do
    conn
    |> put_req_header("authorization", "Bearer #{token}")
    |> dispatch(@endpoint, method, path)
  end

  defp start_server(id, plug) do
    opts = [plug: plug, ip: {127, 0, 0, 1}, port: 0, startup_log: false]
    server = start_supervised!({Bandit, opts}, id: id)
    {:ok, {_ip, port}} = ThousandIsland.listener_info(server)
    port
  end

  defp raw_request(port, token, method, target, headers_and_body) do
    {:ok, socket} = :gen_tcp.connect({127, 0, 0, 1}, port, [:binary, active: false])

    try do
      :ok =
        :gen_tcp.send(socket, [
          method,
          " ",
          target,
          " HTTP/1.1\r\n",
          "Host: 127.0.0.1\r\nAuthorization: Bearer ",
          token,
          "\r\n",
          headers_and_body
        ])

      read_response(socket, [])
    after
      :gen_tcp.close(socket)
    end
  end

  defp read_response(socket, chunks) do
    case :gen_tcp.recv(socket, 0, 2_000) do
      {:ok, chunk} -> read_response(socket, [chunk | chunks])
      {:error, :closed} -> chunks |> Enum.reverse() |> IO.iodata_to_binary()
      {:error, reason} -> flunk("Extension response did not complete (#{reason})")
    end
  end
end
