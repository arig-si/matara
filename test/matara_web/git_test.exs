defmodule MataraWeb.GitTest do
  use MataraWeb.ConnCase, async: false

  import Matara.AcceptanceFixtures

  alias Matara.CrossContext
  alias Matara.Repositories.GitStorage.Walgit
  alias Matara.Work.Projections
  alias Matara.WorkSubscribers
  alias MataraWeb.WorkItemMcp.InProcess

  @moduletag :tmp_dir
  setup %{tmp_dir: dir} do
    previous = System.get_env("MATARA_DATA_DIR")
    System.put_env("MATARA_DATA_DIR", Path.join(dir, "files"))

    on_exit(fn ->
      if previous,
        do: System.put_env("MATARA_DATA_DIR", previous),
        else: System.delete_env("MATARA_DATA_DIR")
    end)

    server = start_supervised!({Bandit, plug: MataraWeb.Endpoint, ip: {127, 0, 0, 1}, port: 0})
    {:ok, {_, port}} = ThousandIsland.listener_info(server)
    {_user, owner} = owner_fixture()
    %{"id" => floor} = resource(owner, :post, "/floors", %{"name" => "Git"})
    [%{"id" => revision}] = resource(owner, :get, "/floors/#{floor}/revisions")
    [%{"id" => group}] = resource(owner, :get, "/revisions/#{revision}/station-groups")

    %{"id" => station} =
      resource(owner, :post, "/revisions/#{revision}/stations", %{
        "group_id" => group,
        "name" => "build",
        "prompt" => "Build."
      })

    resource(owner, :patch, "/station-groups/#{group}", %{"root_station_id" => station})
    {order, item} = submit(owner, floor)

    {:ok,
     base: "http://127.0.0.1:#{port}",
     owner: owner,
     floor: floor,
     order: order,
     item: item,
     scope: worker_scope(item)}
  end

  test "clone addresses and sharing guidance are delivered to Workers", ctx do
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

    call = fn name, arguments ->
      params = %{"name" => name, "arguments" => arguments}

      assert {:ok, %{"isError" => false, "content" => [%{"text" => text}]}} =
               InProcess.handle_request(ctx.scope, %{"method" => "tools/call", "params" => params})

      text
    end

    assert %{"clone_url" => created_url} =
             JSON.decode!(call.("create_repository", %{"name" => "app"}))

    assert %{"data" => [%{"clone_url" => listed_url}]} = JSON.decode!(call.("repositories", %{}))
    assert created_url == runner_url <> path
    assert listed_url == runner_url <> path

    Application.delete_env(:matara, :runner_url)

    assert %{"data" => [%{"clone_url" => public}]} = JSON.decode!(call.("repositories", %{}))
    assert public == public_url <> path

    call.("commit_work_item", %{"understanding" => "Ready"})
    authored_result = "Cloned from #{runner_url}#{path}"
    call.("return_result", %{"result" => authored_result})

    assert %{"result" => ^authored_result} = resource(ctx.owner, :get, "/items/#{ctx.item}")
  end

  test "a user clones a Repository over HTTP and a root return attaches all refs", ctx do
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
    [stored] = Path.wildcard(Path.join(ctx.tmp_dir, "files/**/*.git"))
    git(local, ["push", "--tags", stored, "main"])
    auth = ["-c", "http.#{ctx.base}/.extraHeader=Authorization: Bearer #{ctx.owner}"]
    git(ctx.tmp_dir, auth ++ ["clone", url, copy])
    assert git(copy, ["symbolic-ref", "HEAD"]) == "refs/heads/main"
    assert git(copy, ["rev-parse", "HEAD"]) == git(local, ["rev-parse", "HEAD"])

    {:ok, _} = act(ctx.scope, ctx.item, "commit", %{"understanding" => "Ready"})
    {:ok, _} = act(ctx.scope, ctx.item, "return", %{"result" => "Built"})
    WorkSubscribers.run([Projections.Attachments.projection()])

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

  test "git rejects unknown credentials, unknown Repositories and user pushes", ctx do
    assert {:ok, _} = create_repository(ctx, %{"name" => "app"})
    path = repo_path(ctx.order)
    fetch = path <> "/info/refs?service=git-upload-pack"
    push = path <> "/info/refs?service=git-receive-pack"

    assert %{status: 401, headers: %{"content-type" => ["text/plain" <> _]}} =
             http(ctx.base, "invalid", :get, fetch)

    assert %{status: 403} = http(ctx.base, ctx.owner, :get, push)
    assert %{status: 403} = http(ctx.base, ctx.owner, :post, path <> "/git-receive-pack")
    assert %{status: 404} = http(ctx.base, ctx.owner, :head, fetch)
    assert %{status: 404} = http(ctx.base, ctx.owner, :get, path <> "/HEAD")

    assert %{status: 404, body: "Work Order " <> message} =
             http(ctx.base, ctx.owner, :get, String.replace(fetch, "app.git", "absent.git"))

    assert message == "#{ctx.order} has no Repository absent"
  end

  test "walgit creates and advertises refs through Matara", ctx do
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

    path = "/#{TypeID.uuid(TypeID.from_string!(ctx.floor))}/#{ctx.order}.app"
    assert_receive {"PUT", ^path, "", headers}
    assert {"authorization", "Bearer matara"} in headers

    get_path = path <> ".git/info/refs"
    fetch = repo_path(ctx.order) <> "/info/refs?service=git-upload-pack"

    assert %{status: 200, body: "0000", headers: response_headers} =
             http(ctx.base, ctx.owner, :get, fetch, headers: [{"git-protocol", "version=2"}])

    assert_receive {"GET", ^get_path, "service=git-upload-pack", headers}
    assert {"authorization", "Bearer matara"} in headers
    assert {"git-protocol", "version=2"} in headers
    assert response_headers["content-type"] == ["application/x-git-upload-pack-advertisement"]
    refute Map.has_key?(response_headers, "x-walgit-storage")
  end

  defp create_repository(ctx, attrs) do
    CrossContext.create_repository(ctx.scope, ctx.item, attrs)
  end

  defp submit(owner, floor) do
    %{"id" => order, "root_work_item_id" => item} =
      resource(owner, :post, "/orders", %{
        "floor_id" => floor,
        "title" => "Git",
        "request" => "Build.",
        "budget_nano" => 1_000
      })

    {order, item}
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
