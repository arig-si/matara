defmodule Matara.Revisions.RevisionReadsTest do
  use Matara.DataCase, async: true

  import Matara.WorkFixtures, only: [stranger_scope: 1]

  alias Matara.AcceptanceFixtures
  alias Matara.Accounts
  alias Matara.ByID
  alias Matara.CrossContext
  alias Matara.Revisions
  alias Matara.Work.Ids

  setup do
    scope = Accounts.scope_for_user(AcceptanceFixtures.user(:owner))
    {:ok, floor} = CrossContext.create_floor(scope, %{"name" => "Reads"})
    %{scope: scope, revision: Revisions.get_revision!(scope, floor.default_revision_id)}
  end

  test "handoff_rounds/2 is the value stored on the Revision", ctx do
    {:ok, _} = Revisions.update_revision(ctx.scope, ctx.revision, %{"handoff_rounds" => 9})

    assert Revisions.handoff_rounds(ctx.scope, ctx.revision.id) == 9
  end

  @tag :tmp_dir
  test "load_revision!/2 holds the Revision's Stations, Station Groups and Skills", ctx do
    {:ok, %{data: [group]}} = Revisions.list_groups(ctx.scope, ctx.revision.id, %{})

    for {name, position} <- [{"second", 1}, {"first", 0}] do
      attrs = %{"group_id" => group.id, "name" => name, "position" => position}
      {:ok, _station} = ByID.create_station(ctx.scope, ctx.revision.id, attrs)
    end

    path = Path.join(ctx.tmp_dir, "skill.tar.gz")

    :ok =
      :erl_tar.create(String.to_charlist(path), [{~c"SKILL.md", "# Skill\n"}], [:compressed])

    upload = %Plug.Upload{path: path, content_type: "application/gzip", filename: "skill.tar.gz"}
    {:ok, _skill} = ByID.put_skill(ctx.scope, ctx.revision.id, "packing", upload)

    revision = Revisions.load_revision!(ctx.scope, ctx.revision.id)

    assert Enum.map(revision.stations, & &1.name) == ["first", "second"]
    assert Enum.map(revision.groups, & &1.id) == [group.id]
    assert Enum.map(revision.skills, & &1.name) == ["packing"]
  end

  test "a Runner is refused the Revision", ctx do
    runner = stranger_scope(Ids.new_work_item_id())

    error =
      assert_raise Bodyguard.NotAuthorizedError, fn ->
        Revisions.get_revision!(runner, ctx.revision.id)
      end

    assert error.reason == {:error, {:forbidden, "Only a user can read a Revision."}}
  end

  test "a Runner is refused a Station and a Station Group", ctx do
    {:ok, %{data: [group]}} = Revisions.list_groups(ctx.scope, ctx.revision.id, %{})

    {:ok, station} =
      ByID.create_station(ctx.scope, ctx.revision.id, %{"group_id" => group.id, "name" => "lead"})

    runner = stranger_scope(Ids.new_work_item_id())

    station_error =
      assert_raise Bodyguard.NotAuthorizedError, fn ->
        Revisions.get_station!(runner, station.id)
      end

    group_error =
      assert_raise Bodyguard.NotAuthorizedError, fn ->
        Revisions.get_group!(runner, group.id)
      end

    assert station_error.reason == {:error, {:forbidden, "Only a user can read a Station."}}

    assert group_error.reason ==
             {:error, {:forbidden, "Only a user can read a Station Group."}}
  end
end
