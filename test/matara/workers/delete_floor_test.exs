defmodule Matara.Workers.DeleteFloorTest do
  # Not async: the storage failure test swaps the storage backend for everyone.
  use MataraWeb.ConnCase, async: false
  use Oban.Testing, repo: Matara.Repo

  import Ecto.Query
  import Matara.AcceptanceFixtures, only: [owner_fixture: 0, request: 4, resource: 4]

  alias Matara.Accounts.Scope
  alias Matara.{Files, Floors, Repo}
  alias Matara.Files.Storage
  alias Matara.Workers.{DeleteFloor, RemoveFloorFiles}

  defmodule FailingStorage do
    def delete(_floor_id, _digests, _config), do: {:error, :eio}
  end

  setup do
    {owner, token} = owner_fixture()
    %{"id" => floor} = resource(token, :post, "/floors", %{"name" => "Doomed"})
    on_exit(fn -> Files.remove_floor_files(floor) end)

    %{token: token, scope: Scope.for_user(owner), floor: floor}
  end

  test "the request only queues the deletion", %{token: token, floor: floor} do
    assert %{"data" => %{"id" => ^floor}} =
             token |> request(:delete, "/floors/#{floor}", %{}) |> json_response(202)

    assert_enqueued(worker: DeleteFloor, args: %{floor_id: floor})
    assert floor in listed_floors(token)
  end

  test "a Floor with Work Orders is refused and nothing is queued", ctx do
    submit_order(ctx)

    assert ctx.token |> request(:delete, "/floors/#{ctx.floor}", %{}) |> json_response(409)
    refute_enqueued(worker: DeleteFloor)
  end

  @tag :tmp_dir
  test "the jobs delete the Floor and its Files on disk", %{tmp_dir: dir} = ctx do
    digest = put_file(ctx, dir)
    stored = Path.join([Storage.root(), ctx.floor, digest])
    assert File.regular?(stored)

    assert {:ok, _floor} = Floors.delete_floor(ctx.scope, ctx.floor)
    assert %{success: 2, failure: 0} = Oban.drain_queue(queue: :default, with_recursion: true)

    refute ctx.floor in listed_floors(ctx.token)
    refute File.exists?(Path.dirname(stored))
  end

  @tag :tmp_dir
  test "the Floor's delete queues the removal of its Files", %{tmp_dir: dir} = ctx do
    digest = put_file(ctx, dir)

    assert :ok = perform_job(DeleteFloor, %{floor_id: ctx.floor})

    assert_enqueued(worker: RemoveFloorFiles, args: %{floor_id: ctx.floor, digests: [digest]})
  end

  test "deleting a Floor that is already gone succeeds", %{floor: floor} do
    assert :ok = perform_job(DeleteFloor, %{floor_id: floor})
    assert :ok = perform_job(DeleteFloor, %{floor_id: floor})
  end

  test "a Work Order submitted after the request cancels the deletion", ctx do
    assert {:ok, _floor} = Floors.delete_floor(ctx.scope, ctx.floor)
    submit_order(ctx)

    assert {:cancel, _reason} = perform_job(DeleteFloor, %{floor_id: ctx.floor})
    assert ctx.floor in listed_floors(ctx.token)
    refute_enqueued(worker: RemoveFloorFiles)
  end

  test "a storage failure is retried and does not fail the request", ctx do
    previous = Application.get_env(:matara, :file_storage)
    Application.put_env(:matara, :file_storage, {FailingStorage, []})

    on_exit(fn ->
      if previous,
        do: Application.put_env(:matara, :file_storage, previous),
        else: Application.delete_env(:matara, :file_storage)
    end)

    assert ctx.token |> request(:delete, "/floors/#{ctx.floor}", %{}) |> json_response(202)

    # The Floor's delete succeeds; only the storage job fails, and Oban keeps it to retry.
    assert %{success: 1, failure: 1} = Oban.drain_queue(queue: :default, with_recursion: true)
    refute ctx.floor in listed_floors(ctx.token)

    assert [%{state: "retryable", attempt: 1}] =
             Repo.all(from job in Oban.Job, where: job.worker == ^inspect(RemoveFloorFiles))
  end

  defp listed_floors(token) do
    %{"data" => floors} = token |> request(:get, "/floors", %{}) |> json_response(200)
    Enum.map(floors, & &1["id"])
  end

  defp put_file(ctx, dir) do
    upload = %Plug.Upload{path: Path.join(dir, "upload"), filename: "upload"}
    File.write!(upload.path, "bytes of #{ctx.floor}")
    assert {:ok, %{sha256: digest}} = Files.put_file(ctx.scope, ctx.floor, upload)
    digest
  end

  defp submit_order(%{token: token, floor: floor}) do
    %{"default_revision_id" => revision} =
      token
      |> request(:get, "/floors", %{})
      |> json_response(200)
      |> Map.fetch!("data")
      |> Enum.find(&(&1["id"] == floor))

    %{"data" => [%{"id" => top}]} =
      token |> request(:get, "/revisions/#{revision}/groups", %{}) |> json_response(200)

    resource(token, :post, "/revisions/#{revision}/stations", %{
      "name" => "root",
      "group_id" => top,
      "profiles" => [
        %{
          "name" => "standard",
          "model" => "sol",
          "when" => "Normal work",
          "harness" => "codex",
          "recommended" => true
        }
      ]
    })

    resource(token, :post, "/orders", %{
      "floor_id" => floor,
      "title" => "Build",
      "request" => "Build the release",
      "budget_nano" => 100
    })
  end
end
