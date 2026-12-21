defmodule Matara.Revisions.ContentsTest do
  use MataraWeb.ConnCase, async: true

  alias Matara.AcceptanceFixtures
  alias Matara.Access.Scope
  alias Matara.Accounts
  alias Matara.ByID
  alias Matara.CrossContext
  alias Matara.Floors
  alias Matara.Revisions
  alias Matara.Work
  alias Matara.WorkSubscribers

  setup do
    owner = AcceptanceFixtures.user(:owner)
    scope = Accounts.scope_for_user(owner)
    %{scope: scope, subscribers: WorkSubscribers.start()}
  end

  test "lists the newest Revisions first and says whether older ones remain", ctx do
    floor = floor(ctx.scope, "Many")
    fork_times(ctx.scope, floor, 4)

    assert {:ok, %{data: rows, more?: true}} =
             Revisions.list_floor_revisions(ctx.scope, floor.id, nil, 3)

    assert rows |> Enum.map(& &1.number) |> Enum.sort(:desc) == [5, 4, 3]
    assert Enum.all?(rows, &(&1.frozen == false))

    assert {:ok, %{data: rows, more?: false}} =
             Revisions.list_floor_revisions(ctx.scope, floor.id, nil, 5)

    assert length(rows) == 5
  end

  test "keeps the selected Revision in the list when it is older than the newest ones", ctx do
    floor = floor(ctx.scope, "Many")
    fork_times(ctx.scope, floor, 4)

    assert {:ok, %{data: rows, more?: true}} =
             Revisions.list_floor_revisions(ctx.scope, floor.id, 1, 2)

    assert rows |> Enum.map(& &1.number) |> Enum.sort(:desc) == [5, 4, 1]
  end

  test "reads what a Revision holds by its number", ctx do
    floor = floor(ctx.scope, "Holding")
    [group] = groups(ctx.scope, floor.default_revision_id)

    assert {:ok, station} =
             ByID.create_station(ctx.scope, floor.default_revision_id, %{
               "group_id" => group.id,
               "name" => "lead",
               "job" => "Lead the work",
               "prompt" => "A secret prompt",
               "profiles" => [
                 %{
                   "name" => "default",
                   "harness" => "codex",
                   "model" => "gpt-6.2-sol",
                   "when" => "Default",
                   "recommended" => true
                 }
               ]
             })

    assert {:ok, _} =
             ByID.update_group(ctx.scope, group.id, %{"root_station_id" => station.id})

    assert {:ok, contents} = Revisions.read_revision_contents(ctx.scope, floor.id, 1)
    assert contents.revision.number == 1
    assert contents.revision.frozen == false
    assert [%{name: "holding", root_station_id: root}] = contents.groups
    assert root == station.id

    assert [%{name: "lead", job: "Lead the work", profiles: [profile]} = shown] =
             contents.stations

    assert profile == %{
             name: "default",
             harness: "codex",
             model: "gpt-6.2-sol",
             recommended: true
           }

    refute Map.has_key?(shown, :prompt)
    refute Map.has_key?(shown, :setup)
    refute Map.has_key?(shown, :mcp_servers)

    assert {contents.skills, contents.secret_references, contents.extension_references} ==
             {[], [], []}
  end

  test "freezing shows in the read", ctx do
    floor = floor(ctx.scope, "Frozen")
    [group] = groups(ctx.scope, floor.default_revision_id)

    assert {:ok, station} =
             ByID.create_station(ctx.scope, floor.default_revision_id, %{
               "group_id" => group.id,
               "name" => "lead",
               "profiles" => [
                 %{
                   "name" => "default",
                   "harness" => "codex",
                   "model" => "gpt-6.2-sol",
                   "when" => "Default",
                   "recommended" => true
                 }
               ]
             })

    assert {:ok, _} =
             ByID.update_group(ctx.scope, group.id, %{"root_station_id" => station.id})

    assert {:ok, _, _version} =
             Work.submit_work_order(ctx.scope, %{
               "floor_id" => floor.id,
               "title" => "Freeze it",
               "request" => "Deliver it",
               "budget_nano" => 40_000_000_000
             })

    assert {:ok, %{revision: %{frozen: true}}} =
             Revisions.read_revision_contents(ctx.scope, floor.id, 1)

    assert {:ok, %{data: [%{number: 1, frozen: true}]}} =
             Revisions.list_floor_revisions(ctx.scope, floor.id, nil, 10)
  end

  test "an unknown Revision number or Floor is not found", ctx do
    floor = floor(ctx.scope, "Known")
    other = floor(ctx.scope, "Other contents")
    fork_times(ctx.scope, other, 1)

    assert {:error, :not_found} = Revisions.read_revision_contents(ctx.scope, floor.id, 2)
    assert {:error, :not_found} = Revisions.read_revision_contents(ctx.scope, floor.id, 0)

    assert {:error, :not_found} =
             Revisions.read_revision_contents(ctx.scope, Ecto.UUID.generate(), 1)

    assert_raise Ecto.Query.CastError, fn ->
      Revisions.list_floor_revisions(ctx.scope, "not-a-floor", nil, 5)
    end
  end

  test "the system reads a Revision's contents", ctx do
    floor = floor(ctx.scope, "Closed")

    assert {:ok, _} = Revisions.read_revision_contents(Scope.system(), floor.id, 1)
  end

  test "the Floor overview counts Revisions, Stations and open Work Orders", ctx do
    floor = floor(ctx.scope, "Overview")
    [group] = groups(ctx.scope, floor.default_revision_id)

    assert {:ok, _} =
             ByID.create_station(ctx.scope, floor.default_revision_id, %{
               "group_id" => group.id,
               "name" => "lead"
             })

    fork_times(ctx.scope, floor, 1)

    floor = Floors.get_floor!(ctx.scope, floor.id)
    assert {:ok, overview} = CrossContext.floor_overview(ctx.scope, floor)
    assert overview.name == "Overview"
    assert overview.default_revision_number == 1
    assert overview.revision_count == 2
    assert overview.station_count == 1
    assert overview.open == 0
  end

  defp floor(scope, name) do
    assert {:ok, floor} = CrossContext.create_floor(scope, %{"name" => name})
    floor
  end

  defp groups(scope, revision_id) do
    assert {:ok, %{data: groups}} = Revisions.list_groups(scope, revision_id, %{})
    groups
  end

  defp fork_times(scope, floor, times) do
    Enum.reduce(1..times, floor.default_revision_id, fn _n, revision_id ->
      assert {:ok, fork} = Revisions.fork_revision(scope, revision_id)
      fork.id
    end)
  end
end
