defmodule Matara.Floors.UseCases.FilesTest do
  use Matara.DataCase, async: false

  alias Matara.AcceptanceFixtures
  alias Matara.Access.Scope
  alias Matara.Accounts
  alias Matara.ByID
  alias Matara.CrossContext
  alias Matara.Floors
  alias Matara.Ids
  alias Matara.Revisions
  alias Matara.Work

  @moduletag :tmp_dir

  setup %{tmp_dir: dir} do
    previous = System.get_env("MATARA_DATA_DIR")
    System.put_env("MATARA_DATA_DIR", Path.join(dir, "data"))

    on_exit(fn ->
      if previous,
        do: System.put_env("MATARA_DATA_DIR", previous),
        else: System.delete_env("MATARA_DATA_DIR")
    end)

    owner = Accounts.scope_for_user(AcceptanceFixtures.user(:owner))
    admin = Accounts.scope_for_user(AcceptanceFixtures.user(:admin))
    member = Accounts.scope_for_user(AcceptanceFixtures.user(:member))
    viewer = Accounts.scope_for_user(AcceptanceFixtures.user(:viewer))
    {:ok, floor} = CrossContext.create_floor(owner, %{"name" => "Rules"})
    {:ok, %{data: [group]}} = Revisions.list_groups(owner, floor.default_revision_id, %{})

    attrs = %{"group_id" => group.id, "name" => "build"}
    {:ok, _station} = ByID.create_station(owner, floor.default_revision_id, attrs)

    order = %{
      "floor_id" => floor.id,
      "title" => "Delivery",
      "request" => "Prepare the delivery",
      "budget_nano" => 100
    }

    {:ok, %{root_work_item_id: item}, _version} = submit_work_order(member, order)

    {:ok, %{token: token}} =
      mint_worker_token(to_string(item))

    {:ok, runner} = CrossContext.authenticate_token(token)

    %{
      owner: owner,
      admin: admin,
      member: member,
      viewer: viewer,
      runner: runner,
      system: Scope.system(),
      floor: floor.id,
      dir: dir
    }
  end

  describe "Files" do
    test "members and the system write files", ctx do
      assert {:ok, _} = Floors.put_file(ctx.member, ctx.floor, upload(ctx.dir, "member"))
      assert {:ok, _} = Floors.put_file(ctx.system, ctx.floor, upload(ctx.dir, "system"))
      assert {:error, :forbidden} = Floors.put_file(ctx.viewer, ctx.floor, upload(ctx.dir, "v"))
      assert {:error, :forbidden} = Floors.put_file(ctx.runner, ctx.floor, upload(ctx.dir, "r"))
    end

    test "users and runners read files", ctx do
      assert {:ok, %{data: _}} = list_files(ctx.viewer, ctx.floor)
      assert {:ok, %{data: _}} = list_files(ctx.runner, ctx.floor)
    end

    test "the system does not read files", ctx do
      assert {:error, :forbidden} = Floors.list_files(ctx.system, ctx.floor, %{}, nil)

      assert {:error, :forbidden} =
               Floors.fetch_file(ctx.system, ctx.floor, String.duplicate("0", 64), nil)
    end

    test "an unknown floor is not found before the role is checked", ctx do
      assert {:error, :not_found} = list_files(ctx.system, Ids.new_floor_id())
    end
  end

  defp list_files(scope, floor),
    do: Floors.list_files(scope, floor, %{}, Work.attached_files(scope))

  defp upload(dir, name) do
    path = Path.join(dir, "#{name}.txt")
    File.write!(path, "#{name} #{System.unique_integer()}")
    %Plug.Upload{path: path, filename: "#{name}.txt", content_type: "text/plain"}
  end
end
