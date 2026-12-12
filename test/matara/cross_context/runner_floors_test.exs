defmodule Matara.CrossContext.RunnerFloorsTest do
  use MataraWeb.ConnCase, async: false

  import Matara.AcceptanceFixtures,
    only: [
      owner_fixture: 0,
      resource: 3,
      resource: 4,
      runtime_fixture: 1,
      runtime_resource: 4
    ]

  import Matara.CrossContext,
    only: [get_floor_file: 3, list_floor_files: 3]

  alias Matara.Access.Scope
  alias Matara.Accounts
  alias Matara.CrossContext
  alias Matara.Floors
  alias Matara.Revisions

  @moduletag :tmp_dir

  setup %{tmp_dir: tmp_dir} do
    {owner_user, owner} = owner_fixture()
    scope = Accounts.scope_for_user(owner_user)
    runtime = runtime_fixture(owner_user)

    own = floor_with_order(owner, scope, runtime, tmp_dir, "Own")
    other = floor_with_order(owner, scope, runtime, tmp_dir, "Other")
    {:ok, runner} = CrossContext.authenticate_token(own.token)

    %{runner: runner, own: own, other: other, tmp_dir: tmp_dir}
  end

  test "a runner gets not found for the Revisions of another Floor", %{runner: runner} = ctx do
    assert {:error, :not_found} = Revisions.list_revisions(runner, ctx.other.floor, %{})
  end

  test "a runner gets not found for the Files of another Floor", %{runner: runner} = ctx do
    assert {:error, :not_found} = list_floor_files(runner, ctx.other.floor, %{})
    assert {:error, :not_found} = get_floor_file(runner, ctx.other.floor, ctx.other.file)
  end

  test "a runner may not change another Floor", %{runner: runner, other: other} = ctx do
    assert_raise Ecto.NoResultsError, fn -> Floors.get_floor!(runner, other.floor) end
    floor = Floors.get_floor!(Scope.system(), other.floor)
    assert {:error, :forbidden} = CrossContext.update_floor(runner, floor, %{"name" => "Taken"})
    assert {:error, :forbidden} = CrossContext.delete_floor(runner, floor)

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

    token =
      runtime_resource(runtime, :post, "/items/#{item}/runner-token", %{"run" => 1})["token"]

    %{floor: floor, file: file, token: token}
  end
end
