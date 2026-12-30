defmodule Matara.Work.UseCases.S3ReturnUploadsTest do
  use Matara.DataCase, async: false

  import Matara.WorkFixtures
  import Plug.Conn

  alias Matara.Access.Scope
  alias Matara.CrossContext
  alias Matara.Files
  alias Matara.Files.Storage.S3
  alias Matara.Work

  @moduletag :tmp_dir

  setup :assigned_work_order

  setup ctx do
    object_store =
      start_supervised!(
        {Agent, fn -> %{objects: %{}, puts: 0, delete_failures: 0, put_delay_ms: 0} end}
      )

    server =
      start_supervised!({Bandit, plug: {__MODULE__, object_store}, ip: {127, 0, 0, 1}, port: 0})

    {:ok, {_ip, port}} = ThousandIsland.listener_info(server)

    config = [
      endpoint: "http://127.0.0.1:#{port}",
      bucket: "bucket",
      access_key_id: "test",
      secret_access_key: "secret",
      region: "test-region"
    ]

    previous = Application.fetch_env(:matara, :file_storage)
    Application.put_env(:matara, :file_storage, {S3, config})

    on_exit(fn ->
      case previous do
        {:ok, storage} -> Application.put_env(:matara, :file_storage, storage)
        :error -> Application.delete_env(:matara, :file_storage)
      end
    end)

    assert {:ok, _, _} = commit_work_item(ctx.supplier, ctx.root, %{"understanding" => "Ready"})
    %{object_store: object_store}
  end

  test "a rejected distinct upload and an upload to a closed Attempt never PUT to S3", ctx do
    for number <- 1..100 do
      assert {:ok, _} = Work.stage_return_upload(ctx.supplier, upload(ctx, "report #{number}"))
    end

    assert {:error, {:rule, _}} =
             Work.stage_return_upload(ctx.supplier, upload(ctx, "over the limit"))

    assert {:ok, _} = Work.stage_return_upload(ctx.supplier, upload(ctx, "report 1"))
    assert Agent.get(ctx.object_store, & &1.puts) == 100

    assert {:ok, _} =
             CrossContext.act_on_item(ctx.supplier, ctx.root, "return", %{"result" => "Done"})

    assert {:error, {:rule, _}} = Work.stage_return_upload(ctx.supplier, upload(ctx, "too late"))
    assert Agent.get(ctx.object_store, & &1.puts) == 100
  end

  test "a return succeeds while its cleanup retries a storage deletion failure", ctx do
    assert {:ok, digest} = Work.stage_return_upload(ctx.supplier, upload(ctx, "unused"))
    Agent.update(ctx.object_store, &%{&1 | delete_failures: 1})

    assert {:ok, %{state: "in_review", result_text: %{body: "Done"}}} =
             CrossContext.act_on_item(ctx.supplier, ctx.root, "return", %{"result" => "Done"})

    assert Agent.get(ctx.object_store, & &1.objects[digest]) == "unused"
    assert %{failure: 1} = Oban.drain_queue(queue: :default)
    assert Agent.get(ctx.object_store, & &1.objects[digest]) == "unused"
    assert %{success: 1} = Oban.drain_queue(queue: :default, with_scheduled: true)
    refute Agent.get(ctx.object_store, &Map.has_key?(&1.objects, digest))
  end

  test "slow S3 publication succeeds for legacy and deferred transfers with a short DB timeout",
       ctx do
    repo =
      start_supervised!(
        {Repo, name: nil, pool: DBConnection.ConnectionPool, pool_size: 2, timeout: 250}
      )

    previous = Repo.put_dynamic_repo(repo)
    Agent.update(ctx.object_store, &%{&1 | put_delay_ms: 550})
    scope = Scope.system()

    try do
      register = &Files.register_uploads(scope, &1)
      legacy = upload(ctx, "slow legacy #{System.unique_integer([:positive])}")

      assert {:ok, [{_, file}]} = Files.with_upload(scope, legacy.path, nil, register)
      assert {:ok, _} = Files.fetch_file(scope, file.id)
      assert :ok = Files.delete_files(scope, [file])

      deferred = upload(ctx, "slow deferred #{System.unique_integer([:positive])}")
      assert {:ok, [{_, file}]} = Files.with_deferred_upload(scope, deferred.path, register)
      assert {:ok, _} = Files.fetch_file(scope, file.id)
      assert :ok = Files.delete_files(scope, [file])
    after
      Repo.put_dynamic_repo(previous)
    end
  end

  test "a failed registration after publication queues cleanup without touching held bytes",
       ctx do
    assert {:ok, held} = Work.stage_return_upload(ctx.supplier, upload(ctx, "held"))
    scope = Scope.system()

    for bytes <- ["orphan", "held"] do
      assert {:error, :registration_failed} =
               Files.with_deferred_upload(scope, upload(ctx, bytes).path, fn batch ->
                 assert {:ok, [_]} = Files.register_uploads(scope, batch)
                 {:error, :registration_failed}
               end)
    end

    assert Agent.get(ctx.object_store, &(&1.objects |> Map.values() |> Enum.sort())) == [
             "held",
             "orphan"
           ]

    assert %{success: 2} = Oban.drain_queue(queue: :default)
    assert Agent.get(ctx.object_store, & &1.objects) == %{held => "held"}
  end

  defp upload(ctx, contents) do
    path = Path.join(ctx.tmp_dir, "report")
    File.write!(path, contents)
    %Plug.Upload{path: path, filename: "report"}
  end

  def init(agent), do: agent

  def call(%{method: "PUT", path_info: ["bucket", "files", digest]} = conn, agent) do
    {:ok, body, conn} = read_body(conn)
    Process.sleep(Agent.get(agent, & &1.put_delay_ms))

    Agent.update(agent, fn state ->
      %{state | objects: Map.put(state.objects, digest, body), puts: state.puts + 1}
    end)

    send_resp(conn, 200, "")
  end

  def call(%{method: "DELETE", path_info: ["bucket", "files", digest]} = conn, agent) do
    status =
      Agent.get_and_update(agent, fn
        %{delete_failures: failures} = state when failures > 0 ->
          {503, %{state | delete_failures: failures - 1}}

        state ->
          {204, %{state | objects: Map.delete(state.objects, digest)}}
      end)

    send_resp(conn, status, "")
  end
end
