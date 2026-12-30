defmodule Matara.Execution.FileExchangeTest do
  use Matara.DataCase, async: false

  import Matara.ExecutionFixtures
  import Plug.Conn

  alias Matara.Execution.Workbenches
  alias Matara.Execution.Workers.DeleteOldExchangeFiles
  alias Matara.Files.Storage.S3
  alias Matara.Ids
  alias MataraWeb.ExtensionAPI.Router
  alias MataraWeb.ScriptedWorkbenchProvider

  setup do
    objects = start_supervised!({Agent, fn -> %{} end})
    server = start_supervised!({Bandit, plug: {__MODULE__, objects}, ip: {127, 0, 0, 1}, port: 0})
    {:ok, {_ip, port}} = ThousandIsland.listener_info(server)

    config = [
      endpoint: "http://127.0.0.1:#{port}",
      bucket: "bucket",
      access_key_id: "test",
      secret_access_key: "secret",
      region: "test-region"
    ]

    previous = Application.get_env(:matara, :file_storage)
    Application.put_env(:matara, :file_storage, {S3, config})

    on_exit(fn ->
      if previous,
        do: Application.put_env(:matara, :file_storage, previous),
        else: Application.delete_env(:matara, :file_storage)
    end)

    Map.put(setup_execution(dispatcher?: false), :objects, objects)
  end

  defp record(ctx) do
    wb = Ids.new_workbench_id()

    {:ok, _} =
      Workbenches.insert(
        id: wb,
        work_item_id: Ids.new_work_item_id(),
        provider_id: ctx.provider.id,
        offer: "general",
        state: :ready
      )

    to_string(wb)
  end

  defp ask(method, params) do
    handler = Map.fetch!(Router.handlers(), method)
    handler.handle_request("com.example.a", method, params)
  end

  defp fetch(method, url, body \\ nil),
    do: Req.request!(method: method, url: url, body: body, retry: false)

  test "file/read has the provider send the file to storage and answers where to get it", ctx do
    {_agent, provider} = start_agent(ctx, [])
    ScriptedWorkbenchProvider.script(provider, "file/read", {:ok, %{"bytes" => 3}})
    wb = record(ctx)

    assert {:ok, %{url: url, bytes: 3}} =
             ask("file/read", %{"workbenchId" => wb, "path" => "a.jpg"})

    assert_receive {:from_matara, "file/read",
                    %{"workbenchId" => ^wb, "path" => "a.jpg", "to" => to, "timeoutMs" => 120_000}}

    assert to =~ "/bucket/exchange/#{wb}/"
    assert %{status: 200} = fetch(:put, to, "cat")
    assert %{status: 200, body: "cat"} = fetch(:get, url)
    assert %{status: 403} = fetch(:get, String.replace(url, ~r/\?.*/, ""))
  end

  test "file/read passes on why the provider could not send the file", ctx do
    {_agent, provider} = start_agent(ctx, [])
    failed = {:error, -32_008, "Transfer failed", "a.jpg is not a file"}
    ScriptedWorkbenchProvider.script(provider, "file/read", failed)

    assert ask("file/read", %{"workbenchId" => record(ctx), "path" => "a.jpg"}) == failed
  end

  test "file/upload answers where to put a file and where it is fetched from", ctx do
    wb = record(ctx)

    assert {:ok, %{to: to, from: from}} = ask("file/upload", %{"workbenchId" => wb})
    assert to =~ "/bucket/exchange/#{wb}/"
    assert %{status: 200} = fetch(:put, to, "page")
    assert %{status: 200, body: "page"} = fetch(:get, from)
  end

  test "file/write takes the from of file/upload and no other http address", ctx do
    {_agent, provider} = start_agent(ctx, [])
    ScriptedWorkbenchProvider.script(provider, "file/write", {:ok, %{}})
    wb = record(ctx)
    {:ok, %{from: from}} = ask("file/upload", %{"workbenchId" => wb})
    write = %{"workbenchId" => wb, "path" => "web/page.md", "from" => from}

    assert ask("file/write", write) == {:ok, %{}}
    assert_receive {:from_matara, "file/write", %{"from" => ^from}}

    for other <- ["http://files.example/page.md", String.replace(from, "/exchange/", "/files/")] do
      assert {:error, -32_602, "Invalid params"} = ask("file/write", %{write | "from" => other})
    end
  end

  test "the job deletes files older than an hour and those of Workbenches that are gone", ctx do
    wb = record(ctx)
    gone = to_string(Ids.new_workbench_id())
    now = DateTime.utc_now()
    old = DateTime.shift(now, second: -3_700)

    Agent.update(ctx.objects, fn _ ->
      %{
        "exchange/#{wb}/new" => now,
        "exchange/#{wb}/old" => old,
        "exchange/#{gone}/new" => now,
        "files/abc" => old
      }
    end)

    assert :ok = DeleteOldExchangeFiles.perform(%Oban.Job{})

    assert ctx.objects |> Agent.get(&Map.keys/1) |> Enum.sort() ==
             ["exchange/#{wb}/new", "files/abc"]
  end

  def init(objects), do: objects

  def call(%{path_info: ["bucket"]} = conn, objects) do
    conn = fetch_query_params(conn)
    assert [authorization] = get_req_header(conn, "authorization")
    assert authorization =~ "AWS4-HMAC-SHA256 Credential=test/"
    %{"list-type" => "2", "prefix" => prefix} = conn.query_params

    {page, rest} =
      objects
      |> Agent.get(& &1)
      |> Enum.filter(fn {key, _at} -> String.starts_with?(key, prefix) end)
      |> Enum.sort()
      |> Enum.drop(String.to_integer(conn.query_params["continuation-token"] || "0"))
      |> Enum.split(2)

    contents =
      Enum.map(page, fn {key, at} ->
        "<Contents><Key>#{key}</Key><LastModified>#{DateTime.to_iso8601(at)}</LastModified></Contents>"
      end)

    next =
      if rest != [] do
        seen = String.to_integer(conn.query_params["continuation-token"] || "0") + 2
        "<NextContinuationToken>#{seen}</NextContinuationToken>"
      end

    send_resp(conn, 200, """
    <?xml version="1.0" encoding="UTF-8"?>
    <ListBucketResult xmlns="http://s3.amazonaws.com/doc/2006-03-01/">#{contents}#{next}</ListBucketResult>
    """)
  end

  def call(%{path_info: ["bucket" | key]} = conn, objects) do
    key = Enum.join(key, "/")
    conn = fetch_query_params(conn)
    signed? = is_map_key(conn.query_params, "X-Amz-Signature")

    case conn.method do
      "DELETE" ->
        assert [_authorization] = get_req_header(conn, "authorization")
        Agent.update(objects, &Map.delete(&1, key))
        send_resp(conn, 204, "")

      "PUT" when signed? ->
        {:ok, body, conn} = read_body(conn)
        Agent.update(objects, &Map.put(&1, key, body))
        send_resp(conn, 200, "")

      "GET" when signed? ->
        send_resp(conn, 200, Agent.get(objects, & &1[key]))

      _unsigned ->
        send_resp(conn, 403, "")
    end
  end
end
