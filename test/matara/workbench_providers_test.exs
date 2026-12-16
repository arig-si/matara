defmodule Matara.WorkbenchProvidersTest do
  use Matara.DataCase, async: true

  import Matara.WorkbenchProvidersFixtures

  alias Matara.Access.Scope
  alias Matara.Floors
  alias Matara.WorkbenchProviders
  alias Matara.WorkbenchProviders.WorkbenchProvider

  @owner %Scope{kind: :user, role: :owner}

  describe "workbench_providers" do
    @invalid_attrs %{name: nil}

    test "list_workbench_providers/1 returns all workbench_providers" do
      workbench_provider = workbench_provider_fixture(@owner)

      assert WorkbenchProviders.list_workbench_providers(@owner) == [workbench_provider]
    end

    test "get_workbench_provider!/2 returns the workbench_provider with given id" do
      workbench_provider = workbench_provider_fixture(@owner)

      assert WorkbenchProviders.get_workbench_provider!(@owner, workbench_provider.id) ==
               workbench_provider
    end

    test "create_workbench_provider/2 with valid data creates a workbench_provider" do
      valid_attrs = %{name: "Studio"}

      assert {:ok, %WorkbenchProvider{} = workbench_provider} =
               WorkbenchProviders.create_workbench_provider(@owner, valid_attrs)

      assert workbench_provider.name == "Studio"
    end

    test "create_workbench_provider/2 with invalid data returns error changeset" do
      assert {:error, %Ecto.Changeset{}} =
               WorkbenchProviders.create_workbench_provider(@owner, @invalid_attrs)
    end

    test "update_workbench_provider/3 with valid data updates the workbench_provider" do
      workbench_provider = workbench_provider_fixture(@owner)
      update_attrs = %{name: "Home GPU"}

      assert {:ok, %WorkbenchProvider{} = workbench_provider} =
               WorkbenchProviders.update_workbench_provider(
                 @owner,
                 workbench_provider,
                 update_attrs
               )

      assert workbench_provider.name == "Home GPU"
    end

    test "update_workbench_provider/3 with invalid data returns error changeset" do
      workbench_provider = workbench_provider_fixture(@owner)

      assert {:error, %Ecto.Changeset{}} =
               WorkbenchProviders.update_workbench_provider(
                 @owner,
                 workbench_provider,
                 @invalid_attrs
               )

      assert workbench_provider ==
               WorkbenchProviders.get_workbench_provider!(@owner, workbench_provider.id)
    end

    test "delete_workbench_provider/2 deletes the workbench_provider" do
      workbench_provider = workbench_provider_fixture(@owner)

      assert {:ok, %WorkbenchProvider{}} =
               WorkbenchProviders.delete_workbench_provider(@owner, workbench_provider)

      assert_raise Ecto.NoResultsError, fn ->
        WorkbenchProviders.get_workbench_provider!(@owner, workbench_provider.id)
      end
    end

    test "change_workbench_provider/2 returns a workbench_provider changeset" do
      workbench_provider = workbench_provider_fixture(@owner)

      assert %Ecto.Changeset{} =
               WorkbenchProviders.change_workbench_provider(@owner, workbench_provider)
    end

    test "change_workbench_provider/3 casts grants on a new provider without saving it" do
      {:ok, floor} = Floors.create_floor(@owner, %{name: "Studio"})

      changeset =
        WorkbenchProviders.change_workbench_provider(@owner, %WorkbenchProvider{}, %{
          "name" => "Home GPU",
          "floor_grants" => [%{"floor_id" => floor.id}]
        })

      assert changeset.valid?
      assert [%{floor_id: floor_id}] = apply_changes(changeset).floor_grants
      assert floor_id == floor.id
      assert WorkbenchProviders.list_workbench_providers(@owner) == []
    end

    test "duplicate names return a changeset error" do
      provider = workbench_provider_fixture(@owner)

      assert {:error, changeset} =
               WorkbenchProviders.create_workbench_provider(@owner, %{name: provider.name})

      assert errors_on(changeset).name
    end

    test "only owners can manage Workbench Providers" do
      provider = workbench_provider_fixture(@owner)

      for scope <- [%Scope{kind: :user, role: :admin}, %Scope{kind: :runtime}, Scope.system()] do
        assert {:error, :forbidden} = WorkbenchProviders.list_workbench_providers(scope)

        assert_raise Bodyguard.NotAuthorizedError, fn ->
          WorkbenchProviders.get_workbench_provider!(scope, provider.id)
        end

        assert {:error, :forbidden} =
                 WorkbenchProviders.create_workbench_provider(scope, %{name: "Other"})

        assert {:error, :forbidden} =
                 WorkbenchProviders.update_workbench_provider(scope, provider, %{floor_grants: []})

        assert {:error, :forbidden} =
                 WorkbenchProviders.delete_workbench_provider(scope, provider)

        assert {:error, :forbidden} =
                 WorkbenchProviders.change_workbench_provider(scope, provider)
      end
    end
  end

  describe "floor_grants" do
    setup do
      {:ok, floor} = Floors.create_floor(@owner, %{name: "Studio"})
      provider = workbench_provider_fixture(@owner, %{floor_grants: [%{floor_id: floor.id}]})
      %{floor: floor, provider: provider}
    end

    test "update replaces floor_grants, omission preserves them and an empty list clears them", %{
      provider: provider,
      floor: floor
    } do
      {:ok, other} = Floors.create_floor(@owner, %{name: "Other"})

      assert {:ok, provider} =
               WorkbenchProviders.update_workbench_provider(@owner, provider, %{
                 "floor_grants" => [%{"floor_id" => floor.id}, %{"floor_id" => other.id}]
               })

      assert Enum.sort(Enum.map(provider.floor_grants, & &1.floor_id)) ==
               Enum.sort([floor.id, other.id])

      assert {:ok, provider} =
               WorkbenchProviders.update_workbench_provider(@owner, provider, %{
                 floor_grants: [%{floor_id: other.id}]
               })

      assert {:ok, provider} =
               WorkbenchProviders.update_workbench_provider(@owner, provider, %{name: "Home GPU"})

      assert [%{floor_id: remaining}] =
               WorkbenchProviders.get_workbench_provider!(@owner, provider.id).floor_grants

      assert remaining == other.id

      assert {:ok, %{floor_grants: []}} =
               WorkbenchProviders.update_workbench_provider(@owner, provider, %{floor_grants: []})
    end

    test "invalid floor_grants roll back the entire provider update", %{
      provider: provider,
      floor: floor
    } do
      for invalid <- [
            nil,
            [%{floor_id: "invalid"}],
            [%{floor_id: Ecto.UUID.generate()}],
            [%{floor_id: floor.id}, %{floor_id: floor.id}]
          ] do
        assert {:error, changeset} =
                 WorkbenchProviders.update_workbench_provider(@owner, provider, %{
                   name: "changed",
                   floor_grants: invalid
                 })

        assert errors_on(changeset).floor_grants
      end

      assert WorkbenchProviders.get_workbench_provider!(@owner, provider.id) == provider
    end

    test "deleting a Floor removes its grants", %{floor: floor, provider: provider} do
      {:ok, _} = Floors.delete_floor(@owner, floor)
      {:ok, _} = Floors.hard_delete_floor(Scope.system(), floor.id)
      assert WorkbenchProviders.get_workbench_provider!(@owner, provider.id).floor_grants == []
    end

    test "deleting a provider removes only its own grants", %{provider: provider, floor: floor} do
      other = workbench_provider_fixture(@owner, %{floor_grants: [%{floor_id: floor.id}]})

      assert {:ok, _} = WorkbenchProviders.delete_workbench_provider(@owner, provider)
      refute Repo.exists?(Ecto.assoc(provider, :floor_grants))
      assert WorkbenchProviders.list_workbench_providers(@owner) == [other]
    end
  end
end
