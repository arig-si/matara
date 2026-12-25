defmodule Matara.Revisions.UseCases.RevisionsTest do
  use Matara.DataCase, async: true

  alias Matara.AcceptanceFixtures
  alias Matara.Accounts
  alias Matara.ByID
  alias Matara.CrossContext
  alias Matara.Ids
  alias Matara.Revisions

  setup do
    scope = Accounts.scope_for_user(AcceptanceFixtures.user(:owner))
    {:ok, floor} = CrossContext.create_floor(scope, %{"name" => "Revision reads"})
    %{scope: scope, revision: Revisions.get_revision!(scope, floor.default_revision_id)}
  end

  describe "handoff_rounds/2" do
    test "is the value stored on the Revision", ctx do
      {:ok, _} = Revisions.update_revision(ctx.scope, ctx.revision, %{"handoff_rounds" => 9})

      assert Revisions.handoff_rounds(ctx.scope, ctx.revision.id) == 9
    end
  end

  describe "get_revision!/2" do
    @tag :tmp_dir
    test "holds the Revision's Stations, Station Groups and Skills", ctx do
      {:ok, %{data: [group]}} = Revisions.list_groups(ctx.scope, ctx.revision.id, %{})

      for {name, position} <- [{"second", 1}, {"first", 0}] do
        attrs = %{"group_id" => group.id, "name" => name, "position" => position}
        {:ok, _station} = ByID.create_station(ctx.scope, ctx.revision.id, attrs)
      end

      path = Path.join(ctx.tmp_dir, "skill.tar.gz")

      :ok =
        :erl_tar.create(String.to_charlist(path), [{~c"SKILL.md", "# Skill\n"}], [:compressed])

      upload = %Plug.Upload{
        path: path,
        content_type: "application/gzip",
        filename: "skill.tar.gz"
      }

      {:ok, _skill} = ByID.put_skill(ctx.scope, ctx.revision.id, "packing", upload)

      revision = Revisions.get_revision!(ctx.scope, ctx.revision.id)

      assert Enum.map(revision.stations, & &1.name) == ["first", "second"]
      assert Enum.map(revision.groups, & &1.id) == [group.id]
      assert Enum.map(revision.skills, & &1.name) == ["packing"]
    end

    test "refuses a Worker", ctx do
      worker = stranger_scope(Ids.new_work_item_id())

      error =
        assert_raise Bodyguard.NotAuthorizedError, fn ->
          Revisions.get_revision!(worker, ctx.revision.id)
        end

      assert error.reason == {:error, {:forbidden, "Only a user can read a Revision."}}
    end
  end

  describe "update_revision/3" do
    test "does not update a Revision frozen after it was read", ctx do
      Repo.update!(Ecto.Changeset.change(ctx.revision, frozen: true))

      assert {:error, changeset} =
               Revisions.update_revision(ctx.scope, ctx.revision, %{"handoff_rounds" => 9})

      assert %{revision: ["is frozen"]} = errors_on(changeset)

      assert %{handoff_rounds: 5, frozen: true} =
               Revisions.get_revision!(ctx.scope, ctx.revision.id)
    end
  end
end
