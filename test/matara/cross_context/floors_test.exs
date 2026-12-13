defmodule Matara.CrossContext.FloorsTest do
  use Matara.DataCase, async: true

  import Ecto.Query
  import Matara.AcceptanceFixtures, only: [user: 1]
  import Matara.ByID, only: [rename_floor: 3]
  import Matara.CrossContext, only: [create_floor: 2, list_floors: 2]

  alias Matara.Accounts
  alias Matara.Floors
  alias Matara.Floors.Floor
  alias Matara.Repo
  alias Matara.Revisions.Revision
  alias Matara.Revisions.StationGroup

  setup do
    %{scope: Accounts.scope_for_user(user(:owner))}
  end

  defp row(floor) do
    floor
    |> Map.take([:id, :name, :top_group_name, :default_revision_id])
    |> Map.put(:default_revision_number, 1)
  end

  test "creating a Floor creates Revision 1 with its top Station Group as the default", %{
    scope: scope
  } do
    assert {:ok, floor} = create_floor(scope, %{"name" => "Release", "top_group_name" => "ops"})

    assert %{name: "Release", top_group_name: "ops"} = floor

    assert %Revision{floor_id: floor_id, number: 1} =
             Repo.get!(Revision, floor.default_revision_id)

    assert floor_id == floor.id

    assert [%StationGroup{name: "ops", parent_group_id: nil}] =
             Repo.all(from g in StationGroup, where: g.revision_id == ^floor.default_revision_id)
  end

  test "a user who is not an admin cannot create a Floor and nothing is left behind" do
    member = Accounts.scope_for_user(user(:member))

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

    assert {:ok, %{name: "After"} = renamed} =
             rename_floor(scope, floor.id, %{"name" => "After"})

    assert renamed.default_revision_id == floor.default_revision_id
  end

  test "a default Revision without a top Root Station is refused", %{scope: scope} do
    {:ok, floor} = create_floor(scope, %{"name" => "Rootless"})

    assert {:error, changeset} =
             rename_floor(scope, floor.id, %{"default_revision_id" => floor.default_revision_id})

    assert %{
             default_revision_id: [
               "has a group without a Root Station"
             ]
           } = errors_on(changeset)

    assert %{name: "Rootless"} = Floors.get_floor!(scope, floor.id)
  end

  test "a Revision of another Floor is a changeset error on the default Revision", %{
    scope: scope
  } do
    {:ok, floor} = create_floor(scope, %{"name" => "Mine"})
    {:ok, other} = create_floor(scope, %{"name" => "Theirs"})

    assert {:error, %Ecto.Changeset{errors: errors}} =
             rename_floor(scope, floor.id, %{"default_revision_id" => other.default_revision_id})

    assert Keyword.has_key?(errors, :default_revision_id)
    assert %{default_revision_id: default} = Floors.get_floor!(scope, floor.id)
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

  test "listing Floors adds the default Revision number", %{scope: scope} do
    {:ok, first} = create_floor(scope, %{"name" => "First"})
    {:ok, second} = create_floor(scope, %{"name" => "Second"})

    assert {:ok, %{data: floors, next_after: nil}} = list_floors(scope, %{})
    assert [first, second] |> Enum.sort_by(& &1.id) |> Enum.map(&row/1) == floors
  end
end
