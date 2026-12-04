defmodule Matara.CrossContext.FloorsTest do
  use Matara.DataCase, async: true

  import Ecto.Query
  import Matara.AcceptanceFixtures, only: [person: 1]
  import Matara.CrossContext, only: [create_floor: 2, rename_floor: 3]

  alias Matara.{Accounts, Floors, Repo, Revisions}
  alias Matara.Floors.Floor
  alias Matara.Revisions.{Revision, StationGroup}

  setup do
    %{scope: Accounts.scope_for_user(person(:owner))}
  end

  test "creating a Floor creates Revision 1 with its top Station Group as the default", %{
    scope: scope
  } do
    assert {:ok, floor} = create_floor(scope, %{"name" => "Release", "top_group_name" => "ops"})

    assert %{name: "Release", top_group_name: "ops", default_revision_number: 1} = floor

    assert %Revision{floor_id: floor_id, number: 1} =
             Repo.get!(Revision, floor.default_revision_id)

    assert floor_id == floor.id

    assert [%StationGroup{name: "ops", parent_group_id: nil}] =
             Repo.all(from g in StationGroup, where: g.revision_id == ^floor.default_revision_id)
  end

  test "a person who is not an admin cannot create a Floor and nothing is left behind" do
    member = Accounts.scope_for_user(person(:member))

    assert {:error, :forbidden} = create_floor(member, %{"name" => "Nope"})
    assert Repo.aggregate(Floor, :count) == 0
    assert Repo.aggregate(Revision, :count) == 0
  end

  test "an invalid Floor creates no Revision", %{scope: scope} do
    assert {:error, %Ecto.Changeset{}} = create_floor(scope, %{"name" => ""})
    assert Repo.aggregate(Revision, :count) == 0
  end

  test "renaming a Floor keeps its default Revision", %{scope: scope} do
    {:ok, floor} = create_floor(scope, %{"name" => "Before"})

    assert {:ok, %{name: "After", default_revision_number: 1} = renamed} =
             rename_floor(scope, floor.id, %{"name" => "After"})

    assert renamed.default_revision_id == floor.default_revision_id
  end

  test "choosing a default Revision without a top root Station is a conflict", %{scope: scope} do
    {:ok, floor} = create_floor(scope, %{"name" => "Rootless"})

    assert {:error, :conflict} =
             rename_floor(scope, floor.id, %{"default_revision_id" => floor.default_revision_id})

    assert {:ok, %{name: "Rootless"}} = Floors.fetch_floor(floor.id)
  end

  test "a Revision of another Floor is a changeset error on the default Revision", %{
    scope: scope
  } do
    {:ok, floor} = create_floor(scope, %{"name" => "Mine"})
    {:ok, other} = create_floor(scope, %{"name" => "Theirs"})

    assert {:error, %Ecto.Changeset{errors: errors}} =
             rename_floor(scope, floor.id, %{"default_revision_id" => other.default_revision_id})

    assert Keyword.has_key?(errors, :default_revision_id)
    assert {:ok, %{default_revision_id: default}} = Floors.fetch_floor(floor.id)
    assert default == floor.default_revision_id
  end

  test "a taken name is reported before the default Revision is checked", %{scope: scope} do
    {:ok, floor} = create_floor(scope, %{"name" => "First"})
    {:ok, _other} = create_floor(scope, %{"name" => "Second"})

    assert {:error, %Ecto.Changeset{errors: errors}} =
             rename_floor(scope, floor.id, %{
               "name" => "Second",
               "default_revision_id" => floor.default_revision_id
             })

    assert Keyword.has_key?(errors, :name)
  end

  test "the Revision is found only on its own Floor", %{scope: scope} do
    {:ok, floor} = create_floor(scope, %{"name" => "Own"})
    {:ok, other} = create_floor(scope, %{"name" => "Other"})

    assert {:ok, %Revision{number: 1}} =
             Revisions.fetch_floor_revision(floor.id, floor.default_revision_id)

    assert {:error, :not_found} =
             Revisions.fetch_floor_revision(floor.id, other.default_revision_id)
  end
end
