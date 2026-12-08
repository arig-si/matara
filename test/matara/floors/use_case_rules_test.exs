defmodule Matara.Floors.UseCaseRulesTest do
  use Matara.DataCase, async: false

  alias Matara.{AcceptanceFixtures, Accounts, CrossContext, Floors, Revisions}
  alias Matara.Access.Scope
  alias Matara.Work.Evented

  @moduletag :tmp_dir

  setup %{tmp_dir: dir} do
    previous = System.get_env("MATARA_FILES_DIR")
    System.put_env("MATARA_FILES_DIR", Path.join(dir, "data"))

    on_exit(fn ->
      if previous,
        do: System.put_env("MATARA_FILES_DIR", previous),
        else: System.delete_env("MATARA_FILES_DIR")
    end)

    owner = Accounts.scope_for_user(AcceptanceFixtures.person(:owner))
    admin = Accounts.scope_for_user(AcceptanceFixtures.person(:admin))
    member = Accounts.scope_for_user(AcceptanceFixtures.person(:member))
    viewer = Accounts.scope_for_user(AcceptanceFixtures.person(:viewer))
    {:ok, floor} = CrossContext.create_floor(owner, %{"name" => "Rules"})
    {:ok, %{data: [group]}} = Revisions.list_groups(owner, floor.default_revision_id, %{})

    attrs = %{"group_id" => group.id, "name" => "build"}
    {:ok, _station} = Revisions.create_station(owner, floor.default_revision_id, attrs)

    order = %{
      "floor_id" => floor.id,
      "title" => "Delivery",
      "request" => "Prepare the delivery",
      "budget_nano" => 100
    }

    {:ok, %{root_work_item_id: item}} = Evented.submit_work_order(member, order)

    {:ok, runtime} =
      CrossContext.authenticate_token(AcceptanceFixtures.runtime_fixture(owner.user))

    {:ok, %{token: token}} = Evented.mint_runner_token(runtime, to_string(item), %{"run" => 1})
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
      assert {:ok, _} = Floors.rename_floor(ctx.admin, ctx.floor, %{"name" => "Renamed"})
      assert {:error, :forbidden} = Floors.create_floor(ctx.member, %{"name" => "Third"})
      assert {:error, :forbidden} = Floors.rename_floor(ctx.member, ctx.floor, %{"name" => "X"})
      assert {:error, :forbidden} = Floors.mark_floor_deleted(ctx.member, ctx.floor)
      assert {:error, :forbidden} = Floors.create_floor(ctx.runtime, %{"name" => "Third"})
      assert {:error, :forbidden} = Floors.rename_floor(ctx.runner, ctx.floor, %{"name" => "X"})
      assert {:ok, _} = Floors.mark_floor_deleted(ctx.owner, ctx.floor)
    end

    test "admins set the default revision; the system does too", ctx do
      {:ok, floor} = Matara.Repo.fetch(Matara.Floors.Floor, ctx.floor)
      revision = floor.default_revision_id

      assert {:ok, _} = Floors.set_default_revision(ctx.admin, floor, revision)
      assert {:ok, _} = Floors.set_default_revision(ctx.owner, floor, revision)
      assert {:ok, _} = Floors.set_default_revision(ctx.system, floor, revision)
      assert {:error, :forbidden} = Floors.set_default_revision(ctx.member, floor, revision)
      assert {:error, :forbidden} = Floors.set_default_revision(ctx.viewer, floor, revision)
      assert {:error, :forbidden} = Floors.set_default_revision(ctx.runtime, floor, revision)
      assert {:error, :forbidden} = Floors.set_default_revision(ctx.runner, floor, revision)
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

    test "people and runners read files; the runtime does not", ctx do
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
    test "people list secrets", ctx do
      assert {:ok, %{data: []}} = Floors.list_secrets(ctx.viewer, ctx.floor, %{})
      assert {:error, :forbidden} = Floors.list_secrets(ctx.runtime, ctx.floor, %{})
      assert {:error, :forbidden} = Floors.list_secrets(ctx.runner, ctx.floor, %{})
      assert {:error, :forbidden} = Floors.list_secrets(ctx.system, ctx.floor, %{})
    end

    test "only the owner sets and deletes secrets", ctx do
      assert {:ok, _} = Floors.set_secret(ctx.owner, ctx.floor, "token", "value")
      assert {:ok, _} = Floors.delete_secret(ctx.owner, ctx.floor, "token")
      assert {:error, :forbidden} = Floors.set_secret(ctx.admin, ctx.floor, "token", "value")
      assert {:error, :forbidden} = Floors.delete_secret(ctx.admin, ctx.floor, "token")
      assert {:error, :forbidden} = Floors.set_secret(ctx.runtime, ctx.floor, "token", "value")
      assert {:error, :forbidden} = Floors.set_secret(ctx.runner, ctx.floor, "token", "value")
      assert {:error, :forbidden} = Floors.set_secret(ctx.system, ctx.floor, "token", "value")
    end
  end

  defp list_files(scope, floor),
    do: Floors.list_files(scope, floor, %{}, Evented.attached_files(scope))

  defp upload(dir, name) do
    path = Path.join(dir, "#{name}.txt")
    File.write!(path, "#{name} #{System.unique_integer()}")
    %Plug.Upload{path: path, filename: "#{name}.txt", content_type: "text/plain"}
  end
end
