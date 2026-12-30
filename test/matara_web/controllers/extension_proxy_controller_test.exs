defmodule MataraWeb.ExtensionProxyControllerTest do
  use MataraWeb.ConnCase, async: false

  import ExUnit.CaptureLog

  alias Matara.AcceptanceFixtures
  alias Matara.Accounts
  alias Matara.Extensions
  alias MataraWeb.ExtensionRequest
  alias MataraWeb.ScriptedExtension

  @identifier "com.example.clone"
  @root "/ext/#{@identifier}"

  setup %{conn: conn} do
    Extensions.subscribe_to_faults()
    start_supervised!({MataraWeb.ExtensionAPI.Endpoint, callers: [self()]})
    assert_receive {:extension_faults, []}, 2_000

    url = ScriptedExtension.start!(http: &answer/1)
    owner = Accounts.scope_for_user(AcceptanceFixtures.user(:owner))

    {:ok, %{key: key}} =
      Extensions.register(owner, @identifier, %{"title" => "Clone", "websocket_url" => url})

    assert_receive {:from_matara, socket, %{"method" => "initialize"} = request}, 2_000
    assert_receive {:extension_faults, [_unavailable]}, 2_000

    routes = [
      %{"path" => "/return", "public" => true},
      %{"path" => "/hooks/*", "public" => true},
      %{"path" => "/echo", "public" => true},
      %{"path" => "/members"}
    ]

    ScriptedExtension.answer_initialize(socket, request, %{"routes" => routes})
    assert_receive {:extension_faults, []}, 2_000

    user = AcceptanceFixtures.user(:member)

    %{
      conn: log_in_user(conn, user),
      user: user,
      scope: Accounts.scope_for_user(user),
      owner: owner,
      key: key,
      url: url
    }
  end

  defp answer(%{request_path: "/redirect"} = conn) do
    conn
    |> Plug.Conn.put_resp_header("location", "https://github.com/apps/new")
    |> Plug.Conn.send_resp(302, "")
  end

  defp answer(%{request_path: "/slow"} = conn) do
    Process.sleep(300)
    Plug.Conn.send_resp(conn, 200, "late")
  end

  defp answer(%{request_path: "/echo"} = conn) do
    {:ok, body, conn} = Plug.Conn.read_body(conn)
    conn = Plug.Conn.send_chunked(conn, 201)
    {:ok, conn} = Plug.Conn.chunk(conn, "#{byte_size(body)} bytes: ")
    {:ok, conn} = Plug.Conn.chunk(conn, binary_part(body, 0, 9))
    conn
  end

  defp answer(%{request_path: "/steady"} = conn) do
    for _ <- 1..6, reduce: Plug.Conn.send_chunked(conn, 200) do
      conn ->
        Process.sleep(50)
        {:ok, conn} = Plug.Conn.chunk(conn, ".")
        conn
    end
  end

  defp answer(%{request_path: "/broken"} = conn) do
    {:ok, conn} = conn |> Plug.Conn.send_chunked(200) |> Plug.Conn.chunk("half")
    Process.sleep(300)
    conn
  end

  defp answer(%{request_path: "/headers"} = conn) do
    conn
    |> Plug.Conn.put_resp_cookie("theirs", "1")
    |> Plug.Conn.put_resp_header("cache-control", "public")
    |> Plug.Conn.put_resp_header("connection", "x-hop")
    |> Plug.Conn.put_resp_header("x-hop", "dropped")
    |> Plug.Conn.send_resp(418, "teapot")
  end

  defp answer(conn), do: Plug.Conn.send_resp(conn, 200, "ok")

  defp received do
    assert_receive {:extension_request, request}, 2_000
    request
  end

  defp values(headers, name), do: for({^name, value} <- headers, do: value)

  test "sends the request with the user's headers and without the browser's own", ctx do
    conn =
      ctx.conn
      |> put_req_header("cookie", "a=b")
      |> put_req_header("authorization", "Bearer browser")
      |> put_req_header("matara-user-role", "owner")
      |> put_req_header("matara-other", "x")
      |> put_req_header("matara-forwarded-authorization", "Bearer forged")
      |> put_req_header("x-kept", "kept")
      |> get("#{@root}/a%20b/c/?q=1&q=%202|{}")

    assert response(conn, 200) == "ok"

    %{headers: headers} = request = received()
    assert %{method: "GET", path: "/a%20b/c/", query: "q=1&q=%202%7C%7B%7D"} = request
    assert values(headers, "authorization") == ["Bearer " <> ctx.key]
    assert values(headers, "matara-forwarded-authorization") == ["Bearer browser"]
    assert values(headers, "matara-user-id") == [to_string(ctx.user.id)]
    assert values(headers, "matara-user-role") == ["member"]
    assert values(headers, "matara-base-url") == ["#{MataraWeb.Endpoint.url()}#{@root}/"]
    assert values(headers, "x-kept") == ["kept"]
    assert values(headers, "cookie") == []
    assert values(headers, "matara-other") == []
  end

  test "passes the answer back without its cookies and hop-by-hop headers", ctx do
    conn = get(ctx.conn, "#{@root}/headers")

    assert response(conn, 418) == "teapot"
    assert get_resp_header(conn, "cache-control") == ["public"]
    assert get_resp_header(conn, "x-hop") == []
    refute Enum.any?(get_resp_header(conn, "set-cookie"), &(&1 =~ "theirs"))
  end

  test "passes a redirect to the browser", ctx do
    conn = get(ctx.conn, "#{@root}/redirect")

    assert conn.status == 302
    assert get_resp_header(conn, "location") == ["https://github.com/apps/new"]
  end

  test "answers HEAD", ctx do
    assert ctx.conn |> head("#{@root}/a") |> response(200) == ""
  end

  test "passes a post on, whatever its body holds", ctx do
    body = "{not json" <> String.duplicate("x", 3_000_000)

    conn =
      build_conn()
      |> put_req_header("content-type", "application/json")
      |> post("#{@root}/echo", body)

    assert response(conn, 201) == "3000009 bytes: {not json"
    assert %{method: "POST", headers: headers} = received()
    assert values(headers, "content-type") == ["application/json"]
    assert values(headers, "matara-user-id") == []

    conn =
      ctx.conn
      |> put_req_header("origin", MataraWeb.Endpoint.url())
      |> put_req_header("content-type", "application/x-www-form-urlencoded")
      |> post("#{@root}/headers", "api_key=1")

    assert response(conn, 418) == "teapot"
    assert values(received().headers, "matara-user-id") == [to_string(ctx.user.id)]
  end

  test "refuses a user's post that another site may have sent", ctx do
    %{host: host, port: port} = URI.parse(MataraWeb.Endpoint.url())

    for origin <- [nil, "null", "https://example.com", "http://#{host}:#{port + 1}"],
        path <- ["/a", "/echo"] do
      conn = if origin, do: put_req_header(ctx.conn, "origin", origin), else: ctx.conn

      assert conn |> post(@root <> path, %{}) |> response(403)
    end

    refute_received {:extension_request, _request}
  end

  test "redirects to log-in when not signed in" do
    for method <- [:get, :post] do
      conn = dispatch(build_conn(), @endpoint, method, "#{@root}/a")

      assert redirected_to(conn) == ~p"/users/log-in"
    end

    refute_received {:extension_request, _request}
  end

  test "lets a visitor who is not signed in through to a public route", ctx do
    for path <- ["/return", "/hooks/a/b"] do
      conn = build_conn() |> put_req_header("matara-user-role", "owner") |> get(@root <> path)

      assert response(conn, 200) == "ok"
      assert %{path: ^path, headers: headers} = received()
      assert values(headers, "matara-user-id") == []
      assert values(headers, "matara-user-role") == []
      assert values(headers, "matara-base-url") == ["#{MataraWeb.Endpoint.url()}#{@root}/"]
    end

    assert ctx.conn |> get("#{@root}/return") |> response(200)
    assert values(received().headers, "matara-user-id") == [to_string(ctx.user.id)]
  end

  test "keeps every other route behind the log-in" do
    for path <- ["/return/", "/return/a", "/hooks", "/hooks%2Fa", "/members"] do
      assert redirected_to(get(build_conn(), @root <> path)) == ~p"/users/log-in"
    end

    assert build_conn() |> get("#{@root}/hooks/%2e%2e/members") |> response(404)
    refute_received {:extension_request, _request}
  end

  test "answers 405 for any other method", ctx do
    for method <- [:put, :patch, :delete, :options, "TRACE"] do
      conn = dispatch(ctx.conn, @endpoint, method, "#{@root}/a")

      assert response(conn, 405)
    end

    refute_received {:extension_request, _request}
  end

  test "answers 404 for an unknown or disabled Extension", ctx do
    assert ctx.conn |> get("/ext/com.example.none/a") |> response(404)

    extension = Extensions.get_extension!(ctx.owner, @identifier)
    {:ok, _} = Extensions.set_enabled(ctx.owner, extension, %{"enabled" => false})

    assert ctx.conn |> get("#{@root}/a") |> response(404)
    refute_received {:extension_request, _request}
  end

  test "answers 404 for a path with dot segments", ctx do
    assert ctx.conn |> get("#{@root}/a/%2e%2e/%2E%2E%2Fb") |> response(404)
    refute_received {:extension_request, _request}
  end

  test "keeps a path that names another host at the Extension", ctx do
    for rest <- ["/example.com/a", "http://example.com/a", "%2F%2Fexample.com/a"] do
      assert ctx.conn |> get("#{@root}/#{rest}") |> response(200)
      assert received().path =~ "example.com/a"
    end
  end

  test "answers 502 for an Extension that is not connected, without dialing it", ctx do
    url = ScriptedExtension.start!(status: 401)

    capture_log(fn ->
      {:ok, _} =
        Extensions.register(ctx.owner, "com.example.gone", %{
          "title" => "Gone",
          "websocket_url" => url
        })

      assert ctx.conn |> get("/ext/com.example.gone/a") |> response(502)
    end)

    refute_received {:extension_request, _request}
  end

  test "answers 504 for an Extension that does not answer in time", ctx do
    allow_silence(50)

    {conn, log} = with_log(fn -> get(ctx.conn, "#{@root}/slow") end)

    refute response(conn, 504) =~ ctx.key
    refute log =~ ctx.key
  end

  test "waits as long as the answer keeps coming", ctx do
    allow_silence(200)
    assert ctx.conn |> get("#{@root}/steady") |> response(200) == "......"
  end

  test "breaks an answer off when the Extension goes silent in the middle", ctx do
    allow_silence(50)
    assert_raise Req.TransportError, fn -> get(ctx.conn, "#{@root}/broken") end
  end

  defp allow_silence(milliseconds) do
    Application.put_env(:matara, :extension_silence, milliseconds)
    on_exit(fn -> Application.delete_env(:matara, :extension_silence) end)
  end

  describe "ExtensionRequest.send/4" do
    test "resolves a path that starts with / at the root of the address", ctx do
      assert String.ends_with?(ctx.url, "/matara")

      assert {:ok, %{status: 200, body: "ok"}} =
               ExtensionRequest.send(ctx.scope, @identifier, "/settings")

      assert received().path == "/settings"
    end

    test "sends nothing to another host", ctx do
      for path <- ["//example.com/a", "http://example.com/a"] do
        assert ExtensionRequest.send(ctx.scope, @identifier, path) ==
                 {:error, :bad_gateway}
      end
    end
  end
end
