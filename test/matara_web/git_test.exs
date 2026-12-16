defmodule MataraWeb.GitTest do
  use MataraWeb.ConnCase, async: false

  import Matara.AcceptanceFixtures

  alias Matara.CrossContext
  alias Matara.Repositories.GitStorage.Walgit
  alias Matara.Work
  alias Matara.Work.Projections
  alias Matara.WorkSubscribers

  @moduletag :tmp_dir
  setup %{tmp_dir: dir} do
    previous = System.get_env("MATARA_FILES_DIR")
    System.put_env("MATARA_FILES_DIR", Path.join(dir, "files"))

    on_exit(fn ->
      if previous,
        do: System.put_env("MATARA_FILES_DIR", previous),
        else: System.delete_env("MATARA_FILES_DIR")
    end)

    server = start_supervised!({Bandit, plug: MataraWeb.Endpoint, ip: {127, 0, 0, 1}, port: 0})
    {:ok, {_, port}} = ThousandIsland.listener_info(server)
    {user, owner} = owner_fixture()
    %{"id" => floor} = resource(owner, :post, "/floors", %{"name" => "Git"})
    [%{"id" => revision}] = resource(owner, :get, "/floors/#{floor}/revisions")
    [%{"id" => group}] = resource(owner, :get, "/revisions/#{revision}/groups")

    %{"id" => station} =
      resource(owner, :post, "/revisions/#{revision}/stations", %{
        "group_id" => group,
        "name" => "build",
        "prompt" => "Build."
      })

    resource(owner, :patch, "/groups/#{group}", %{"root_station_id" => station})
    runtime = runtime_fixture(user)
    {order, item, runner} = submit(owner, runtime, floor)

    {:ok,
     base: "http://127.0.0.1:#{port}",
     owner: owner,
     floor: floor,
     runtime: runtime,
     order: order,
     item: item,
     runner: runner}
  end

  test "clone addresses and sharing guidance are delivered to runners", ctx do
    alias MataraWeb.Endpoint

    runner_url = "http://matara:4000"
    path = repo_path(ctx.order)
    public_url = Endpoint.url()
    refute public_url == runner_url
    previous = Application.fetch_env(:matara, :runner_url)

    on_exit(fn ->
      case previous do
        {:ok, url} -> Application.put_env(:matara, :runner_url, url)
        :error -> Application.delete_env(:matara, :runner_url)
      end
    end)

    Application.put_env(:matara, :runner_url, runner_url)
    mcp = "/worker/v1/mcp"
    protocol = "2025-11-25"

    init = %{
      jsonrpc: "2.0",
      id: 1,
      method: "initialize",
      params: %{
        protocolVersion: protocol,
        capabilities: %{},
        clientInfo: %{name: "git", version: "1"}
      }
    }

    headers = [{"accept", "application/json"}]
    assert %{status: 403} = http(ctx.base, ctx.owner, :post, mcp, headers: headers, json: init)

    assert %{status: 200, headers: %{"mcp-session-id" => [session]}} =
             http(ctx.base, ctx.runner, :post, mcp, headers: headers, json: init)

    headers = headers ++ [{"mcp-session-id", session}, {"mcp-protocol-version", protocol}]

    assert %{status: 202} =
             http(ctx.base, ctx.runner, :post, mcp,
               headers: headers,
               json: %{jsonrpc: "2.0", method: "notifications/initialized"}
             )

    call = fn name, arguments ->
      request = %{
        jsonrpc: "2.0",
        id: 2,
        method: "tools/call",
        params: %{name: name, arguments: arguments}
      }

      assert %{status: 200, body: %{"result" => result}} =
               http(ctx.base, ctx.runner, :post, mcp, headers: headers, json: request)

      assert %{"isError" => false, "content" => [%{"text" => text}]} = result
      text
    end

    created = call.("create_repository", %{"name" => "app"})
    listed = call.("repositories", %{})

    for response <- [created, listed] do
      assert response =~ "Clone URL: #{runner_url}#{path}"
      assert response =~ "Use the clone address only for your own Git operations."
      assert response =~ "Keep it out of results and answers."
      assert response =~ "download deliverable repositories"
    end

    Application.delete_env(:matara, :runner_url)
    assert call.("repositories", %{}) =~ "Clone URL: #{public_url}#{path}"

    call.("commit_work_item", %{"understanding" => "Ready"})
    authored_result = "Cloned from #{runner_url}#{path}"
    call.("return_result", %{"result" => authored_result})

    assert %{"result" => ^authored_result} = resource(ctx.owner, :get, "/items/#{ctx.item}")
  end

  test "a runner creates, pushes and clones over HTTP and a root return attaches all refs", ctx do
    assert {:ok, %{name: "app"}} =
             create_repository(ctx, %{"name" => "app", "deliverable" => true})

    url = ctx.base <> repo_path(ctx.order)
    local = Path.join(ctx.tmp_dir, "local")
    copy = Path.join(ctx.tmp_dir, "copy")
    git(ctx.tmp_dir, ["init", "-b", "main", local])
    File.write!(Path.join(local, "payload"), :crypto.strong_rand_bytes(1_100_000))
    git(local, ["add", "payload"])

    git(local, ~w(-c user.name=Test -c user.email=test@example.test commit -m Change))
    git(local, ["tag", "release"])
    auth = fn token -> ["-c", "http.#{ctx.base}/.extraHeader=Authorization: Bearer #{token}"] end
    git(local, auth.(ctx.runner) ++ ["push", "--tags", url, "main"])
    git(ctx.tmp_dir, auth.(ctx.runner) ++ ["clone", url, copy])
    git(ctx.tmp_dir, auth.(ctx.owner) ++ ["clone", url, copy <> "-user"])
    assert git(copy, ["symbolic-ref", "HEAD"]) == "refs/heads/main"
    assert git(copy, ["rev-parse", "HEAD"]) == git(local, ["rev-parse", "HEAD"])

    {:ok, scope} = CrossContext.authenticate_token(ctx.runner)
    {:ok, _} = Work.act(scope, ctx.item, "commit", %{"understanding" => "Ready"})
    {:ok, _} = Work.act(scope, ctx.item, "return", %{"result" => "Built"})
    [Projections.Attachments.projection()] |> WorkSubscribers.start() |> WorkSubscribers.settle()

    assert %{"returned_attachments" => [%{"label" => "app.bundle", "file_sha256" => sha}]} =
             resource(ctx.owner, :get, "/items/#{ctx.item}")

    assert %{status: 200, body: bytes} =
             http(ctx.base, ctx.owner, :get, "/rest/v1/floors/#{ctx.floor}/files/#{sha}")

    bundle = Path.join(ctx.tmp_dir, "app.bundle")
    File.write!(bundle, bytes)
    refs = git(copy, ["bundle", "list-heads", bundle])
    assert refs =~ "refs/heads/main"
    assert refs =~ "refs/tags/release"
  end

  test "git rejects cross-order and runtime credentials and user pushes", ctx do
    assert {:ok, _} = create_repository(ctx, %{"name" => "app"})
    {_, _, outsider} = submit(ctx.owner, ctx.runtime, ctx.floor)
    path = repo_path(ctx.order)
    fetch = path <> "/info/refs?service=git-upload-pack"
    push = path <> "/info/refs?service=git-receive-pack"

    assert %{status: 401, headers: %{"content-type" => ["text/plain" <> _]}} =
             http(ctx.base, "invalid", :get, fetch)

    assert %{status: 403} = http(ctx.base, ctx.runtime, :get, fetch)
    assert %{status: 403, body: refusal} = http(ctx.base, outsider, :get, fetch)

    assert refusal ==
             "Only a user or the Worker of a Work Item of Work Order #{ctx.order} can " <>
               "fetch from the Repositories of it."

    assert %{status: 403} = http(ctx.base, ctx.owner, :get, push)
    assert %{status: 403} = http(ctx.base, ctx.owner, :post, path <> "/git-receive-pack")
    assert %{status: 404} = http(ctx.base, ctx.runner, :head, fetch)
    assert %{status: 404} = http(ctx.base, ctx.runner, :get, path <> "/HEAD")

    assert %{status: 404, body: "Work Order " <> message} =
             http(ctx.base, ctx.runner, :get, String.replace(fetch, "app.git", "absent.git"))

    assert message == "#{ctx.order} has no Repository absent"
  end

  test "walgit creates, advertises refs and accepts a streamed push through Matara", ctx do
    import Plug.Conn

    parent = self()

    service = fn conn, _ ->
      send(parent, {conn.method, conn.request_path, conn.query_string, conn.req_headers})

      case conn.method do
        "PUT" ->
          send_resp(conn, 201, "")

        "GET" ->
          conn
          |> put_resp_header("content-type", "application/x-git-upload-pack-advertisement")
          |> put_resp_header("x-walgit-storage", "private")
          |> send_resp(200, "0000")

        "POST" ->
          {:ok, pack, conn} = read_body(conn)
          send(parent, {:pack, pack})
          send_resp(conn, 200, "0000")
      end
    end

    server =
      start_supervised!({Bandit, plug: service, ip: {127, 0, 0, 1}, port: 0}, id: :walgit_test)

    {:ok, {_, port}} = ThousandIsland.listener_info(server)

    for {key, value} <- [
          {Matara.Repositories.GitStorage, Walgit},
          {Walgit, [url: "http://127.0.0.1:#{port}", token: "matara"]}
        ] do
      old = Application.fetch_env(:matara, key)
      Application.put_env(:matara, key, value)

      on_exit(fn ->
        case old do
          {:ok, value} -> Application.put_env(:matara, key, value)
          :error -> Application.delete_env(:matara, key)
        end
      end)
    end

    assert {:ok, _} = create_repository(ctx, %{"name" => "app"})

    path = "/#{ctx.floor}/#{ctx.order}.app"
    assert_receive {"PUT", ^path, "", headers}
    assert {"authorization", "Bearer matara"} in headers

    get_path = path <> ".git/info/refs"
    fetch = repo_path(ctx.order) <> "/info/refs?service=git-upload-pack"

    assert %{status: 200, body: "0000", headers: response_headers} =
             http(ctx.base, ctx.runner, :get, fetch, headers: [{"git-protocol", "version=2"}])

    assert_receive {"GET", ^get_path, "service=git-upload-pack", headers}
    assert {"authorization", "Bearer matara"} in headers
    assert {"git-protocol", "version=2"} in headers
    assert response_headers["content-type"] == ["application/x-git-upload-pack-advertisement"]
    refute Map.has_key?(response_headers, "x-walgit-storage")

    pack = :binary.copy("pack", 33_000)
    rpc = repo_path(ctx.order) <> "/git-receive-pack"
    body = Stream.map([pack], & &1)
    assert %{status: 200, body: "0000"} = http(ctx.base, ctx.runner, :post, rpc, body: body)
    assert_receive {:pack, ^pack}
  end

  defp create_repository(ctx, attrs) do
    assert {:ok, scope} = CrossContext.authenticate_token(ctx.runner)
    CrossContext.create_repository(scope, ctx.item, attrs)
  end

  defp submit(owner, runtime, floor) do
    %{"id" => order, "root_item_id" => item} =
      resource(owner, :post, "/orders", %{
        "floor_id" => floor,
        "title" => "Git",
        "request" => "Build.",
        "budget_nano" => 1_000
      })

    %{"token" => runner} =
      runtime_resource(runtime, :post, "/items/#{item}/runner-token", %{"run" => 1})

    {order, item, runner}
  end

  defp repo_path(order), do: "/work_orders/#{order}/git/app.git"

  defp http(base, token, method, path, options \\ []) do
    Req.request!(
      [url: base <> path, method: method, auth: {:bearer, token}, retry: false] ++ options
    )
  end

  defp git(dir, args) do
    {output, status} = System.cmd("git", args, cd: dir, stderr_to_stdout: true)
    assert status == 0, output
    String.trim(output)
  end
end
