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
  @policy "sandbox allow-forms allow-top-navigation"
  @origin_wide ~w(accept-ch alt-svc clear-site-data critical-ch expect-ct nel
                  origin-agent-cluster public-key-pins public-key-pins-report-only
                  report-to reporting-endpoints service-worker-allowed set-cookie2
                  strict-transport-security)

  setup %{conn: conn} do
    start_supervised!({Matara.Extensions.Supervisor, callers: [self()]})
    Extensions.subscribe_to_faults()

    url = ScriptedExtension.start!(http: &answer/1)
    owner = Accounts.scope_for_user(AcceptanceFixtures.user(:owner))
    {:ok, %{key: key}} = Extensions.register(owner, @identifier, %{"websocket_url" => url})

    assert_receive {:from_matara, socket, %{"method" => "initialize"} = request}, 2_000
    ScriptedExtension.answer_initialize(socket, request)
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

  defp answer(%{request_path: "/headers"} = conn) do
    conn
    |> Plug.Conn.put_resp_cookie("theirs", "1")
    |> Plug.Conn.put_resp_header("x-theirs", "kept")
    |> Plug.Conn.put_resp_header("connection", "x-hop")
    |> Plug.Conn.put_resp_header("x-hop", "dropped")
    |> Plug.Conn.put_resp_header("keep-alive", "timeout=5")
    |> Plug.Conn.put_resp_header("content-security-policy", "default-src 'self'")
    |> Plug.Conn.put_resp_content_type("application/javascript")
    |> Plug.Conn.send_resp(418, "teapot")
  end

  defp answer(%{request_path: "/origin-wide"} = conn) do
    @origin_wide
    |> Enum.reduce(conn, &Plug.Conn.put_resp_header(&2, &1, "theirs"))
    |> Plug.Conn.put_resp_header("x-request-id", "theirs")
    |> Plug.Conn.put_resp_header("cache-control", "public")
    |> Plug.Conn.send_resp(200, "ok")
  end

  defp answer(%{request_path: "/large/" <> size} = conn),
    do: Plug.Conn.send_resp(conn, 200, String.duplicate("a", String.to_integer(size)))

  defp answer(conn), do: Plug.Conn.send_resp(conn, 200, "ok")

  defp received do
    assert_receive {:extension_request, request}, 2_000
    request
  end

  defp values(headers, name), do: for({^name, value} <- headers, do: value)

  defp protected(conn), do: put_private(conn, :plug_skip_csrf_protection, false)

  defp with_csrf_token(conn) do
    token = Plug.CSRFProtection.get_csrf_token()
    {put_session(conn, "_csrf_token", Plug.CSRFProtection.dump_state()), token}
  end

  test "sends the request with the user's headers and without the browser's own", ctx do
    conn =
      ctx.conn
      |> put_req_header("cookie", "a=b")
      |> put_req_header("authorization", "Bearer browser")
      |> put_req_header("matara-user-role", "owner")
      |> put_req_header("matara-other", "x")
      |> put_req_header("matara_user_id", "x")
      |> put_req_header("x-csrf-token", "x")
      |> put_req_header("connection", "x-hop")
      |> put_req_header("x-hop", "dropped")
      |> put_req_header("te", "trailers")
      |> put_req_header("x-kept", "kept")
      |> get("#{@root}/a/b?q=1&q=%202|{}")

    assert response(conn, 200) == "ok"
    assert get_resp_header(conn, "content-security-policy") == [@policy]

    %{headers: headers} = request = received()
    assert %{method: "GET", path: "/a/b", query: "q=1&q=%202|{}", body: ""} = request
    assert values(headers, "authorization") == ["Bearer " <> ctx.key]
    assert values(headers, "matara-user-id") == [to_string(ctx.user.id)]
    assert values(headers, "matara-user-role") == ["member"]

    assert values(headers, "matara-base-url") == [
             "#{MataraWeb.Endpoint.url()}#{@root}/"
           ]

    assert values(headers, "x-kept") == ["kept"]

    for name <- ~w(cookie matara-other matara_user_id x-csrf-token x-hop te) do
      assert values(headers, name) == [], name
    end
  end

  test "passes the answer back without its cookies and hop-by-hop headers", ctx do
    conn = get(ctx.conn, "#{@root}/headers")

    assert response(conn, 418) == "teapot"
    assert get_resp_header(conn, "x-theirs") == ["kept"]
    assert get_resp_header(conn, "x-hop") == []
    assert get_resp_header(conn, "keep-alive") == []
    assert get_resp_header(conn, "connection") == []
    refute conn.resp_headers |> values("set-cookie") |> Enum.any?(&(&1 =~ "theirs"))

    assert get_resp_header(conn, "content-security-policy") == [
             "default-src 'self'",
             @policy
           ]
  end

  test "drops headers for the whole origin and keeps Matara's own", ctx do
    conn = get(ctx.conn, "#{@root}/origin-wide")

    assert response(conn, 200)

    for name <- @origin_wide do
      assert get_resp_header(conn, name) == [], name
    end

    assert [id] = get_resp_header(conn, "x-request-id")
    assert id != "theirs"
    assert get_resp_header(conn, "cache-control") == ["max-age=0, private, must-revalidate"]
  end

  test "answers 502 for an answer over 10 MiB", ctx do
    assert ctx.conn |> get("#{@root}/large/10485761") |> response(502)

    conn = get(ctx.conn, "#{@root}/large/10485760")
    assert byte_size(response(conn, 200)) == 10_485_760
  end

  test "answers 405 for a method that echoes, without calling the Extension", ctx do
    for method <- ["TRACE", "trace", "TRACK", "CONNECT"] do
      conn = dispatch(ctx.conn, @endpoint, method, "#{@root}/a")

      assert response(conn, 405)
      assert get_resp_header(conn, "content-security-policy") == [@policy]
    end

    refute_received {:extension_request, _request}
  end

  test "answers 404 for an empty segment before the rest", ctx do
    for path <- ["/ext//#{@identifier}/a", "//ext/#{@identifier}/a"] do
      assert ctx.conn
             |> dispatch(@endpoint, :get, "http://www.example.com" <> path)
             |> response(404)
    end

    refute_received {:extension_request, _request}
  end

  test "keeps a path that names another host at the Extension", ctx do
    for rest <- ["/example.com/a", "http://example.com/a"] do
      assert ctx.conn |> get("#{@root}/#{rest}") |> response(200)
      assert received().path =~ "example.com/a"
    end
  end

  test "passes a redirect to the browser", ctx do
    conn = get(ctx.conn, "#{@root}/redirect")

    assert conn.status == 302
    assert get_resp_header(conn, "location") == ["https://github.com/apps/new"]
  end

  test "keeps a HEAD request and the length the Extension states", ctx do
    conn = head(ctx.conn, "#{@root}/a")

    assert response(conn, 200) == ""
    assert get_resp_header(conn, "content-length") == ["2"]
    assert received().method == "HEAD"
  end

  test "sends a body as it is, also to the root", ctx do
    conn =
      ctx.conn
      |> put_req_header("content-type", "application/json")
      |> put("#{@root}/", ~s({"a":1}))

    assert response(conn, 200)
    assert %{method: "PUT", path: "/", body: ~s({"a":1})} = received()
  end

  test "redirects to log-in when not signed in" do
    for method <- [:get, :post] do
      conn = dispatch(build_conn(), @endpoint, method, "#{@root}/a")

      assert redirected_to(conn) == ~p"/users/log-in"
      assert get_resp_header(conn, "content-security-policy") == [@policy]
    end

    refute_received {:extension_request, _request}
  end

  test "answers 404 for an unknown or disabled Extension", ctx do
    assert ctx.conn |> get("/ext/com.example.none/a") |> response(404)
    assert ctx.conn |> get("/ext/a%00b/a") |> response(404)

    extension = Extensions.get_extension!(ctx.owner, @identifier)
    {:ok, _} = Extensions.set_enabled(ctx.owner, extension, %{"enabled" => false})

    conn = get(ctx.conn, "#{@root}/a")
    assert response(conn, 404)
    assert get_resp_header(conn, "content-security-policy") == [@policy]
    refute_received {:extension_request, _request}
  end

  test "answers 404 for a path with dot segments", ctx do
    assert ctx.conn |> get("#{@root}/a/%2e%2e/%2E%2E/b") |> response(404)
    refute_received {:extension_request, _request}
  end

  test "answers 502 for an Extension that is not connected, without dialing it", ctx do
    url = ScriptedExtension.start!(status: 401)

    capture_log(fn ->
      {:ok, %{key: key}} =
        Extensions.register(ctx.owner, "com.example.gone", %{"websocket_url" => url})

      conn = get(ctx.conn, "/ext/com.example.gone/a")
      refute response(conn, 502) =~ key
    end)

    refute_received {:extension_request, _request}
  end

  test "answers 504 for an Extension that does not answer in time", ctx do
    Application.put_env(:matara, :extension_request_timeout, 50)
    on_exit(fn -> Application.delete_env(:matara, :extension_request_timeout) end)

    {conn, log} = with_log(fn -> get(ctx.conn, "#{@root}/slow") end)

    refute response(conn, 504) =~ ctx.key
    refute log =~ ctx.key
  end

  test "answers 413 for a body over 1 MiB", ctx do
    conn = put_req_header(ctx.conn, "content-type", "application/octet-stream")

    assert conn |> post("#{@root}/a", String.duplicate("a", 1_048_577)) |> response(413)
    refute_received {:extension_request, _request}

    assert conn |> post("#{@root}/a", String.duplicate("a", 1_048_576)) |> response(200)
    assert byte_size(received().body) == 1_048_576
  end

  test "refuses a change without the CSRF token", ctx do
    for method <- [:post, :put, :patch, :delete] do
      conn = ctx.conn |> protected() |> dispatch(@endpoint, method, "#{@root}/a")

      assert response(conn, 403)
      assert get_resp_header(conn, "content-security-policy") == [@policy]
    end

    refute_received {:extension_request, _request}
  end

  test "refuses a change with a wrong CSRF token", ctx do
    {conn, _token} = ctx.conn |> protected() |> with_csrf_token()
    wrong = String.duplicate("A", 56)

    assert conn |> put_req_header("x-csrf-token", wrong) |> delete("#{@root}/a") |> response(403)

    assert conn
           |> put_req_header("content-type", "application/x-www-form-urlencoded")
           |> post("#{@root}/a", "_csrf_token=#{wrong}")
           |> response(403)

    refute_received {:extension_request, _request}
  end

  test "takes the CSRF token from a header or a form field", ctx do
    {conn, token} = ctx.conn |> protected() |> with_csrf_token()

    assert conn |> put_req_header("x-csrf-token", token) |> delete("#{@root}/a") |> response(200)
    assert received().method == "DELETE"

    body = "_method=delete&_csrf_token=#{token}"

    assert conn
           |> put_req_header("content-type", "application/x-www-form-urlencoded")
           |> post("#{@root}/a", body)
           |> response(200)

    assert %{method: "POST", body: ^body} = received()

    body =
      "--b\r\ncontent-disposition: form-data; name=\"_csrf_token\"\r\n\r\n#{token}\r\n--b--\r\n"

    assert conn
           |> put_req_header("content-type", "multipart/form-data; boundary=b")
           |> post("#{@root}/a", body)
           |> response(200)

    assert received().body == body
  end

  describe "ExtensionRequest.send_for_user/6" do
    test "resolves a path that starts with / at the root of the address", ctx do
      assert String.ends_with?(ctx.url, "/matara")

      assert {:ok, %{status: 200, body: "ok"}} =
               ExtensionRequest.send_for_user(ctx.scope, @identifier, "GET", "/settings", [], "")

      assert received().path == "/settings"
    end

    test "sends nothing to another host", ctx do
      for path <- ["//example.com/a", "http://example.com/a"] do
        assert ExtensionRequest.send_for_user(ctx.scope, @identifier, "GET", path, [], "") ==
                 {:error, :bad_gateway}
      end
    end
  end
end
