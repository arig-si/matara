defmodule Matara.Floors.UseCases.FloorsTest do
  use Matara.DataCase, async: false

  import Ecto.Query

  alias Matara.AcceptanceFixtures
  alias Matara.Access.Scope
  alias Matara.Accounts
  alias Matara.ByID
  alias Matara.CrossContext
  alias Matara.Floors
  alias Matara.Floors.Floor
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

  defp backdate(floor, minutes) do
    deleted_at = DateTime.shift(DateTime.utc_now(), minute: -minutes)
    Repo.update_all(from(f in Floor, where: f.id == ^floor), set: [deleted_at: deleted_at])
  end

  describe "get_floor!/2" do
    test "gets a Floor only as a user", ctx do
      {:ok, floor} = CrossContext.create_floor(ctx.owner, %{"name" => "Alpha"})

      assert %{name: "Alpha"} = Floors.get_floor!(ctx.owner, floor.id)

      assert_raise Ecto.NoResultsError, fn ->
        Floors.get_floor!(ctx.owner, Ecto.UUID.generate())
      end

      assert_raise Ecto.Query.CastError, fn ->
        Floors.get_floor!(ctx.owner, "not-a-floor")
      end

      assert {:ok, _} = ByID.mark_floor_deleted(ctx.owner, floor.id)
      assert_raise Ecto.NoResultsError, fn -> Floors.get_floor!(ctx.owner, floor.id) end
    end
  end

  describe "floors_due_for_hard_delete/1" do
    test "a Floor is due for the hard delete 12 hours after its deletion", ctx do
      {:ok, %{id: floor}} = CrossContext.create_floor(ctx.owner, %{"name" => "Waiting"})
      {:ok, _} = ByID.delete_floor(ctx.owner, floor)

      assert {:ok, []} = Floors.floors_due_for_hard_delete(Scope.system())

      backdate(floor, 12 * 60 - 1)
      assert {:ok, []} = Floors.floors_due_for_hard_delete(Scope.system())

      backdate(floor, 12 * 60)
      assert {:ok, [^floor]} = Floors.floors_due_for_hard_delete(Scope.system())
    end
  end

  defp text_upload(dir, text) do
    path = Path.join(dir, "#{text}.txt")
    File.write!(path, "#{text} #{System.unique_integer()}")
    %Plug.Upload{path: path, filename: "#{text}.txt", content_type: "text/plain"}
  end

  describe "the floors table" do
    test "the database refuses to delete a Floor that still has a Floor File", %{
      owner: scope,
      tmp_dir: dir
    } do
      {:ok, %{id: floor}} = CrossContext.create_floor(scope, %{"name" => "Refused"})
      assert {:ok, _} = Floors.put_file(scope, floor, text_upload(dir, "refused"))

      assert_raise Postgrex.Error, ~r/foreign_key_violation/, fn ->
        Repo.transact(fn -> {:ok, Repo.delete_all(from f in Floor, where: f.id == ^floor)} end)
      end

      assert Repo.exists?(from f in Floor, where: f.id == ^floor)
    end
  end
end
