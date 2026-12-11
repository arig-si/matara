defmodule Matara.Floors.UseCaseRulesTest do
  use Matara.DataCase, async: false

  alias Matara.AcceptanceFixtures
  alias Matara.Access.Scope
  alias Matara.Accounts
  alias Matara.ByID
  alias Matara.CrossContext
  alias Matara.Floors
  alias Matara.Revisions
  alias Matara.Runtime
  alias Matara.Work

  @moduletag :tmp_dir

  setup %{tmp_dir: dir} do
    previous = System.get_env("MATARA_FILES_DIR")
    System.put_env("MATARA_FILES_DIR", Path.join(dir, "data"))

    on_exit(fn ->
      if previous,
        do: System.put_env("MATARA_FILES_DIR", previous),
        else: System.delete_env("MATARA_FILES_DIR")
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

    {:ok, %{root_work_item_id: item}} = Work.submit_work_order(member, order)

    {:ok, runtime} =
      CrossContext.authenticate_token(AcceptanceFixtures.runtime_fixture(owner.user))

    {:ok, %{token: token}} = Runtime.mint_runner_token(runtime, to_string(item), %{"run" => 1})
    {:ok, runner} = CrossContext.authenticate_token(token)

    %{
      owner: owner,
      admin: admin,
      member: member,
      viewer: viewer,
      runtime: runtime,
      runner: runner,
      system: Scope.system(),
      floor: floor.id,
      dir: dir
    }
  end

  describe "Floors" do
    test "everyone but an unscoped runner lists floors", ctx do
      assert {:ok, %{data: [_]}} = Floors.list_floors(ctx.viewer, %{}, nil)
      assert {:ok, %{data: [_]}} = Floors.list_floors(ctx.runtime, %{}, nil)
      assert {:ok, %{data: [_]}} = Floors.list_floors(ctx.system, %{}, nil)

      floor_ids = Revisions.visible_floor_ids(ctx.runner)
      assert {:ok, %{data: [_]}} = Floors.list_floors(ctx.runner, %{}, floor_ids)
      assert {:error, :forbidden} = Floors.list_floors(ctx.runner, %{}, nil)
    end

    test "admins create, rename and delete floors", ctx do
      assert {:ok, _} = Floors.create_floor(ctx.admin, %{"name" => "Second"})
      assert {:ok, _} = ByID.rename_floor(ctx.admin, ctx.floor, %{"name" => "Renamed"})
      assert {:error, :forbidden} = Floors.create_floor(ctx.member, %{"name" => "Third"})
      assert {:error, :forbidden} = ByID.rename_floor(ctx.member, ctx.floor, %{"name" => "X"})
      assert {:error, :forbidden} = ByID.mark_floor_deleted(ctx.member, ctx.floor)
      assert {:error, :forbidden} = Floors.create_floor(ctx.runtime, %{"name" => "Third"})
      floor = Floors.get_floor!(ctx.system, ctx.floor)
      assert {:error, :forbidden} = Floors.update_floor(ctx.runner, floor, %{"name" => "X"})
      assert {:error, :forbidden} = Floors.delete_floor(ctx.runtime, floor)
      assert_raise Ecto.NoResultsError, fn -> Floors.get_floor!(ctx.runner, ctx.floor) end
      assert {:ok, _} = ByID.mark_floor_deleted(ctx.owner, ctx.floor)
    end

    test "admins set the default revision; the system does too", ctx do
      floor = Floors.get_floor!(ctx.system, ctx.floor)
      attrs = %{default_revision_id: floor.default_revision_id}

      for scope <- [ctx.admin, ctx.owner, ctx.system] do
        assert {:ok, _} = Floors.update_floor(scope, floor, attrs)
      end

      for scope <- [ctx.member, ctx.viewer, ctx.runtime, ctx.runner] do
        assert {:error, :forbidden} = Floors.update_floor(scope, floor, attrs)
      end
    end

    test "only the system hard-deletes floors", ctx do
      assert {:ok, []} = Floors.floors_due_for_hard_delete(ctx.system)
      assert {:error, :forbidden} = Floors.floors_due_for_hard_delete(ctx.owner)
      assert {:error, :forbidden} = Floors.floors_due_for_hard_delete(ctx.runtime)
      assert {:error, :forbidden} = Floors.floors_due_for_hard_delete(ctx.runner)
    end
  end

  describe "Files" do
    test "members and the system write files", ctx do
      assert {:ok, _} = Floors.put_file(ctx.member, ctx.floor, upload(ctx.dir, "member"))
      assert {:ok, _} = Floors.put_file(ctx.system, ctx.floor, upload(ctx.dir, "system"))
      assert {:error, :forbidden} = Floors.put_file(ctx.viewer, ctx.floor, upload(ctx.dir, "v"))
      assert {:error, :forbidden} = Floors.put_file(ctx.runtime, ctx.floor, upload(ctx.dir, "t"))
      assert {:error, :forbidden} = Floors.put_file(ctx.runner, ctx.floor, upload(ctx.dir, "r"))
    end

    test "users and runners read files; the runtime does not", ctx do
      assert {:ok, %{data: _}} = list_files(ctx.viewer, ctx.floor)
      assert {:ok, %{data: _}} = list_files(ctx.runner, ctx.floor)
      assert {:error, :forbidden} = list_files(ctx.runtime, ctx.floor)
    end

    test "the system does not read files", ctx do
      assert {:error, :forbidden} = Floors.list_files(ctx.system, ctx.floor, %{}, nil)

      assert {:error, :forbidden} =
               Floors.get_file(ctx.system, ctx.floor, String.duplicate("0", 64), nil)

      refute Floors.file_readable?(ctx.system, ctx.floor, String.duplicate("0", 64), nil)
    end

    test "an unknown floor is not found before the role is checked", ctx do
      assert {:error, :not_found} = list_files(ctx.runtime, Ecto.UUID.generate())
    end
  end

  describe "Secrets" do
    test "users list secrets", ctx do
      assert {:ok, %{data: []}} = Floors.list_secrets(ctx.viewer, ctx.floor, %{})
      assert {:error, :forbidden} = Floors.list_secrets(ctx.runtime, ctx.floor, %{})
      assert {:error, :forbidden} = Floors.list_secrets(ctx.runner, ctx.floor, %{})
      assert {:error, :forbidden} = Floors.list_secrets(ctx.system, ctx.floor, %{})
    end

    test "only the owner sets and deletes secrets", ctx do
      assert {:ok, _} = Floors.set_secret(ctx.owner, ctx.floor, "token", "value")
      secret = Floors.get_secret!(ctx.admin, ctx.floor, "token")
      assert {:error, :forbidden} = Floors.delete_secret(ctx.admin, secret)
      assert {:ok, _} = ByID.delete_secret(ctx.owner, ctx.floor, "token")
      assert {:error, :forbidden} = Floors.set_secret(ctx.admin, ctx.floor, "token", "value")
      assert {:error, :forbidden} = Floors.set_secret(ctx.runtime, ctx.floor, "token", "value")
      assert {:error, :forbidden} = Floors.set_secret(ctx.runner, ctx.floor, "token", "value")
      assert {:error, :forbidden} = Floors.set_secret(ctx.system, ctx.floor, "token", "value")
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
