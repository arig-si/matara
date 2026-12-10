defmodule Matara.RuleRefusalsTest do
  use Matara.DataCase, async: true

  import Matara.AcceptanceFixtures, only: [user: 1]
  import Matara.ByID

  alias Matara.{Accounts, CrossContext, Revisions}

  @frozen %{work_orders: ["are still associated with this entry"]}
  @moduletag :tmp_dir

  setup do
    scope = Accounts.scope_for_user(user(:owner))
    {:ok, floor} = CrossContext.create_floor(scope, %{"name" => "Rules"})
    revision_id = floor.default_revision_id
    revision = Revisions.get_revision!(scope, revision_id)
    top = Repo.get_by!(Matara.Revisions.StationGroup, revision_id: revision_id)

    %{scope: scope, floor: floor, revision: revision, revision_id: revision_id, top: top}
  end

  defp group(ctx, name, parent \\ nil) do
    {:ok, group} =
      create_group(ctx.scope, ctx.revision_id, %{
        "name" => name,
        "parent_group_id" => (parent || ctx.top).id
      })

    group
  end

  defp station(ctx, name, group, attrs \\ %{}) do
    {:ok, station} =
      create_station(
        ctx.scope,
        ctx.revision_id,
        Map.merge(%{"name" => name, "group_id" => group.id}, attrs)
      )

    station
  end

  defp upload(dir) do
    path = Path.join(dir, "skill.tar.gz")

    :ok =
      :erl_tar.create(String.to_charlist(path), [{~c"SKILL.md", "# Skill"}], [:compressed])

    %Plug.Upload{path: path, filename: "skill.tar.gz", content_type: "application/gzip"}
  end

  defp refused({:error, %Ecto.Changeset{} = changeset}), do: errors_on(changeset)

  describe "Accounts" do
    test "a second first owner" do
      assert %{role: ["has already been taken"]} =
               refused(Accounts.bootstrap_owner("second@example.com", "a long enough password"))
    end

    test "a token for an email no user has" do
      assert %{email: ["does not exist"]} =
               refused(Accounts.issue_user_token("nobody@example.com"))
    end

    test "an access token for a user that does not exist", ctx do
      attrs = %{"kind" => "user", "subject_id" => Ecto.UUID.generate()}

      assert %{subject_id: ["does not exist"]} =
               refused(Accounts.create_access_token(ctx.scope, attrs))
    end
  end

  describe "Floors" do
    test "a Floor with Work Orders is not deleted", ctx do
      station(ctx, "lead", ctx.top)

      {:ok, _order} =
        Matara.Work.submit_work_order(ctx.scope, %{
          "title" => "Ship it",
          "request" => "Do the work.",
          "floor_id" => ctx.floor.id,
          "budget_nano" => 1_000_000_000
        })

      assert %{work_orders: ["are still associated with this entry"]} =
               refused(delete_floor(ctx.scope, ctx.floor.id))
    end
  end

  describe "a missing Revision on create" do
    test "of a group, a Station and a Skill", ctx do
      missing = Ecto.UUID.generate()
      message = %{revision_id: ["does not exist"]}

      assert refused(create_group(ctx.scope, missing, %{"name" => "ops"})) == message
      assert refused(create_station(ctx.scope, missing, %{"name" => "ops"})) == message
      assert refused(put_skill(ctx.scope, missing, "review", upload(ctx.tmp_dir))) == message
    end
  end

  describe "a frozen Revision" do
    test "refuses every write to what it holds", ctx do
      group = group(ctx, "ops")
      station = station(ctx, "lead", ctx.top)
      {:ok, _skill} = put_skill(ctx.scope, ctx.revision_id, "review", upload(ctx.tmp_dir))
      skill = Revisions.get_skill!(ctx.scope, ctx.revision_id, "review")
      Repo.update!(Ecto.Changeset.change(ctx.revision, frozen: true))

      for result <- [
            create_group(ctx.scope, ctx.revision_id, %{"name" => "qa"}),
            Revisions.update_group(ctx.scope, group, %{"position" => 1}),
            Revisions.delete_group(ctx.scope, group),
            create_station(ctx.scope, ctx.revision_id, %{"name" => "qa"}),
            Revisions.update_station(ctx.scope, station, %{"position" => 1}),
            Revisions.delete_station(ctx.scope, station),
            put_skill(ctx.scope, ctx.revision_id, "deploy", upload(ctx.tmp_dir)),
            Revisions.delete_skill(ctx.scope, skill)
          ] do
        assert refused(result) == @frozen
      end
    end

    test "refuses its own update", ctx do
      Repo.update!(Ecto.Changeset.change(ctx.revision, frozen: true))

      assert %{work_orders: ["are still associated with this entry"]} =
               refused(update_revision(ctx.scope, ctx.revision_id, %{"handoff_rounds" => 9}))
    end
  end

  describe "a Station Group" do
    test "at the top is not deleted or moved", ctx do
      group = group(ctx, "ops")

      assert %{base: ["is reserved"]} =
               refused(delete_group(ctx.scope, ctx.top.id))

      assert %{parent_group_id: ["is invalid"]} =
               refused(update_group(ctx.scope, ctx.top.id, %{"parent_group_id" => group.id}))
    end

    test "that holds a group or a Station is not deleted", ctx do
      parent = group(ctx, "ops")
      group(ctx, "qa", parent)
      staffed = group(ctx, "build")
      station(ctx, "builder", staffed)

      assert %{child_groups: ["are still associated with this entry"]} =
               refused(delete_group(ctx.scope, parent.id))

      assert %{stations: ["are still associated with this entry"]} =
               refused(delete_group(ctx.scope, staffed.id))
    end

    test "refuses a parent it cannot have", ctx do
      parent = group(ctx, "ops")
      child = group(ctx, "qa", parent)
      move = &refused(update_group(ctx.scope, parent.id, %{"parent_group_id" => &1}))

      assert %{parent_group_id: ["can't be blank"]} = move.(nil)
      assert %{parent_group_id: ["is invalid"]} = move.(child.id)

      assert %{parent_group_id: ["does not exist"]} =
               move.(Ecto.UUID.generate())

      assert %{parent_group_id: ["does not exist"]} =
               refused(
                 create_group(ctx.scope, ctx.revision_id, %{
                   "name" => "new",
                   "parent_group_id" => Ecto.UUID.generate()
                 })
               )
    end

    test "refuses a Root Station it cannot have", ctx do
      group = group(ctx, "ops")
      station(ctx, "lead", group)
      elsewhere = station(ctx, "other", ctx.top)
      root = &refused(update_group(ctx.scope, group.id, %{"root_station_id" => &1}))

      assert %{root_station_id: ["can't be blank"]} = root.(nil)
      assert %{root_station_id: ["is invalid"]} = root.(elsewhere.id)

      assert %{root_station_id: ["does not exist"]} =
               root.(Ecto.UUID.generate())
    end
  end

  describe "a Station" do
    test "in a group that does not exist", ctx do
      attrs = %{"name" => "lead", "group_id" => Ecto.UUID.generate()}

      assert %{group_id: ["does not exist"]} =
               refused(create_station(ctx.scope, ctx.revision_id, attrs))
    end

    test "that is a Root Station is not moved", ctx do
      group = group(ctx, "ops")
      root = station(ctx, "lead", group)

      assert %{rooted_group: ["is still associated with this entry"]} =
               refused(update_station(ctx.scope, root.id, %{"group_id" => ctx.top.id}))
    end

    test "that is a Root Station beside others is not deleted", ctx do
      root = station(ctx, "lead", ctx.top)
      station(ctx, "helper", ctx.top)

      assert %{rooted_group: ["is still associated with this entry"]} =
               refused(delete_station(ctx.scope, root.id))
    end

    test "that the default Revision needs is not deleted", ctx do
      root = station(ctx, "lead", ctx.top)

      assert %{default_revision: ["is still associated with this entry"]} =
               refused(delete_station(ctx.scope, root.id))
    end
  end

  describe "a Skill" do
    test "that a Station uses is not deleted", ctx do
      {:ok, _skill} = put_skill(ctx.scope, ctx.revision_id, "review", upload(ctx.tmp_dir))
      station(ctx, "lead", ctx.top, %{"skills" => ["review"]})

      assert %{stations: ["are still associated with this entry"]} =
               refused(delete_skill(ctx.scope, ctx.revision_id, "review"))
    end
  end
end
