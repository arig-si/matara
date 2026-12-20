defmodule Matara.Floors.UseCases.FloorsTest do
  use Matara.DataCase, async: false

  alias Matara.AcceptanceFixtures
  alias Matara.Access.Scope
  alias Matara.Accounts
  alias Matara.ByID
  alias Matara.CrossContext
  alias Matara.Floors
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

    {:ok, %{root_work_item_id: item}, _version} = Work.submit_work_order(member, order)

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

  describe "Floors" do
    test "users and the system list floors, a runner does not", ctx do
      assert {:ok, %{data: [_]}} = Floors.list_floors(ctx.viewer, %{})
      assert {:ok, %{data: [_]}} = Floors.list_floors(ctx.system, %{})

      assert {:error, {:forbidden, "Only a user can list Floors."}} =
               Floors.list_floors(ctx.runner, %{})
    end

    test "admins create, rename and delete floors", ctx do
      assert {:ok, _} = Floors.create_floor(ctx.admin, %{"name" => "Second"})
      assert {:ok, _} = ByID.rename_floor(ctx.admin, ctx.floor, %{"name" => "Renamed"})
      assert {:error, :forbidden} = Floors.create_floor(ctx.member, %{"name" => "Third"})
      assert {:error, :forbidden} = ByID.rename_floor(ctx.member, ctx.floor, %{"name" => "X"})
      assert {:error, :forbidden} = ByID.mark_floor_deleted(ctx.member, ctx.floor)
      floor = Floors.get_floor!(ctx.system, ctx.floor)
      assert {:error, :forbidden} = Floors.update_floor(ctx.runner, floor, %{"name" => "X"})
      assert_raise Ecto.NoResultsError, fn -> Floors.get_floor!(ctx.runner, ctx.floor) end
      assert {:ok, _} = ByID.mark_floor_deleted(ctx.owner, ctx.floor)
    end

    test "admins set the default revision; the system does too", ctx do
      floor = Floors.get_floor!(ctx.system, ctx.floor)
      attrs = %{default_revision_id: floor.default_revision_id}

      for scope <- [ctx.admin, ctx.owner, ctx.system] do
        assert {:ok, _} = Floors.update_floor(scope, floor, attrs)
      end

      for scope <- [ctx.member, ctx.viewer, ctx.runner] do
        assert {:error, :forbidden} = Floors.update_floor(scope, floor, attrs)
      end
    end

    test "only the system hard-deletes floors", ctx do
      assert {:ok, []} = Floors.floors_due_for_hard_delete(ctx.system)
      assert {:error, :forbidden} = Floors.floors_due_for_hard_delete(ctx.owner)
      assert {:error, :forbidden} = Floors.floors_due_for_hard_delete(ctx.runner)
    end
  end
end
