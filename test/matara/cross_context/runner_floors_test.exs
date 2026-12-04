defmodule Matara.CrossContext.RunnerFloorsTest do
  use MataraWeb.ConnCase, async: false

  import Matara.AcceptanceFixtures,
    only: [owner_fixture: 0, resource: 3, resource: 4, runtime_fixture: 1]

  import Matara.CrossContext,
    only: [
      delete_floor: 2,
      get_floor_file: 3,
      list_floor_files: 3,
      list_floors: 2,
      rename_floor: 3
    ]

  alias Matara.{Accounts, Floors, Revisions, Work}
  alias Matara.Work.Attachments

  @moduletag :tmp_dir

  setup %{tmp_dir: tmp_dir} do
    {owner_user, owner} = owner_fixture()
    scope = Accounts.scope_for_user(owner_user)
    runtime = runtime_fixture(owner_user)

    own = floor_with_order(owner, scope, runtime, tmp_dir, "Own")
    other = floor_with_order(owner, scope, runtime, tmp_dir, "Other")
    {:ok, runner} = Accounts.authenticate_token(own.token)

    %{runner: runner, own: own, other: other, tmp_dir: tmp_dir}
  end

  test "a runner lists only its own Floor", %{runner: runner, own: own} do
    assert {:ok, %{data: [%{id: id}]}} = list_floors(runner, %{})
    assert id == own.floor
  end

  test "a runner reaching Floors without the restriction gets no Floors", %{runner: runner} do
    assert {:error, :forbidden} = Floors.list_floors(runner, %{}, nil)
  end

  test "a runner lists Revisions only of its own Floor", %{runner: runner} = ctx do
    assert {:ok, %{data: [%{id: revision}]}} =
             Revisions.list_revisions(runner, ctx.own.floor, %{})

    assert revision == ctx.own.revision
    assert {:error, :not_found} = Revisions.list_revisions(runner, ctx.other.floor, %{})
  end

  test "a runner lists and reads Files only of its own Floor", %{runner: runner} = ctx do
    assert {:ok, %{data: [%{sha256: sha256}]}} = list_floor_files(runner, ctx.own.floor, %{})
    assert sha256 == ctx.own.file
    assert {:ok, %{sha256: ^sha256}} = get_floor_file(runner, ctx.own.floor, ctx.own.file)

    assert {:error, :not_found} = list_floor_files(runner, ctx.other.floor, %{})
    assert {:error, :not_found} = get_floor_file(runner, ctx.other.floor, ctx.other.file)
    assert {:error, :not_found} = get_floor_file(runner, ctx.own.floor, ctx.other.file)
  end

  test "a runner reads input Files only of its own Work Item", %{runner: runner} = ctx do
    assert {:ok, %{sha256: sha256}} = Work.get_input_file(runner, ctx.own.item, ctx.own.file)
    assert sha256 == ctx.own.file
    assert {:error, :not_found} = Work.get_input_file(runner, ctx.other.item, ctx.other.file)
  end

  test "a runner can attach Files only of its own Floor", %{runner: runner} = ctx do
    assert Attachments.file_attachable?(runner, ctx.own.floor, ctx.own.file)
    refute Attachments.file_attachable?(runner, ctx.other.floor, ctx.other.file)
    refute Attachments.file_attachable?(runner, ctx.own.floor, ctx.other.file)
  end

  test "a runner may not change another Floor", %{runner: runner, other: other} = ctx do
    assert {:error, :forbidden} = rename_floor(runner, other.floor, %{"name" => "Taken"})
    assert {:error, :forbidden} = delete_floor(runner, other.floor)

    path = Path.join(ctx.tmp_dir, "upload.txt")
    File.write!(path, "upload")
    upload = %Plug.Upload{path: path, content_type: "text/plain", filename: "upload.txt"}
    assert {:error, :forbidden} = Floors.put_file(runner, other.floor, upload)
  end

  defp floor_with_order(owner, scope, runtime, tmp_dir, name) do
    %{"id" => floor} = resource(owner, :post, "/floors", %{"name" => name})
    [%{"id" => revision}] = resource(owner, :get, "/floors/#{floor}/revisions")
    [%{"id" => group}] = resource(owner, :get, "/revisions/#{revision}/groups")

    %{"id" => station} =
      resource(owner, :post, "/revisions/#{revision}/stations", %{
        "group_id" => group,
        "name" => "lead"
      })

    resource(owner, :patch, "/groups/#{group}", %{"root_station_id" => station})

    path = Path.join(tmp_dir, "#{name}.txt")
    File.write!(path, "#{name} input")
    upload = %Plug.Upload{path: path, content_type: "text/plain", filename: "#{name}.txt"}
    {:ok, %{sha256: file}} = Floors.put_file(scope, floor, upload)

    %{"root_item_id" => item} =
      resource(owner, :post, "/orders", %{
        "floor_id" => floor,
        "revision_id" => revision,
        "title" => name,
        "request" => "Work on #{name}",
        "budget_nano" => 100,
        "attachments" => [%{"label" => "Input", "file_sha256" => file}]
      })

    token = resource(runtime, :post, "/items/#{item}/runner-token", %{"run" => 1})["token"]

    %{floor: floor, revision: revision, file: file, item: item, token: token}
  end
end
