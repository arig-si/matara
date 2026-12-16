defmodule Matara.WorkbenchProvidersTest do
  use Matara.DataCase, async: true

  alias Matara.Access.Scope
  alias Matara.Floors
  alias Matara.WorkbenchProviders

  setup do
    owner = %Scope{kind: :user, role: :owner}
    {:ok, floor} = Floors.create_floor(owner, %{name: "Studio"})

    {:ok, provider} = WorkbenchProviders.create_workbench_provider(owner, %{"name" => "home"})

    %{owner: owner, workbench_provider: provider, floor: floor}
  end

  test "only an owner can administer Workbench Providers", %{workbench_provider: provider} do
    for scope <- [%Scope{kind: :user, role: :admin}, %Scope{kind: :runtime}, Scope.system()] do
      assert {:error, :forbidden} = WorkbenchProviders.list_workbench_providers(scope)

      assert {:error, :forbidden} =
               WorkbenchProviders.create_workbench_provider(scope, %{name: "other"})

      assert {:error, :forbidden} =
               WorkbenchProviders.update_workbench_provider(scope, provider, %{floor_grants: []})

      assert {:error, :forbidden} = WorkbenchProviders.delete_workbench_provider(scope, provider)
    end
  end

  test "provider names must be present and unique", %{owner: owner} do
    for name <- ["", "home"] do
      assert {:error, changeset} =
               WorkbenchProviders.create_workbench_provider(owner, %{name: name})

      assert errors_on(changeset).name
    end
  end

  test "update replaces floor_grants, omission preserves them and an empty list clears them",
       ctx do
    %{owner: owner, workbench_provider: provider, floor: studio} = ctx
    {:ok, other} = Floors.create_floor(owner, %{name: "Other"})

    assert {:ok, provider} =
             WorkbenchProviders.update_workbench_provider(owner, provider, %{
               "floor_grants" => [%{"floor_id" => studio.id}, %{"floor_id" => other.id}]
             })

    assert Enum.sort(Enum.map(provider.floor_grants, & &1.floor_id)) ==
             Enum.sort([studio.id, other.id])

    assert {:ok, provider} =
             WorkbenchProviders.update_workbench_provider(owner, provider, %{
               floor_grants: [%{floor_id: other.id}]
             })

    assert [%{floor_id: remaining}] = provider.floor_grants
    assert remaining == other.id

    assert {:ok, provider} =
             WorkbenchProviders.update_workbench_provider(owner, provider, %{name: "Home GPU"})

    assert [%{floor_id: ^remaining}] = provider.floor_grants
    assert provider.name == "Home GPU"

    assert {:ok, %{floor_grants: []}} =
             WorkbenchProviders.update_workbench_provider(owner, provider, %{floor_grants: []})
  end

  test "creation accepts floor_grants and updates affect only that provider", ctx do
    %{owner: owner, workbench_provider: home, floor: floor} = ctx
    attrs = %{name: "cloud", floor_grants: [%{floor_id: floor.id}]}

    {:ok, _} = WorkbenchProviders.create_workbench_provider(owner, attrs)

    {:ok, home} =
      WorkbenchProviders.update_workbench_provider(owner, home, Map.take(attrs, [:floor_grants]))

    {:ok, _} = WorkbenchProviders.update_workbench_provider(owner, home, %{floor_grants: []})

    assert {:ok,
            [
              %{name: "cloud", floor_grants: [%{floor_id: granted}]},
              %{name: "home", floor_grants: []}
            ]} = WorkbenchProviders.list_workbench_providers(owner)

    assert granted == floor.id
  end

  test "invalid floor_grants roll back the entire provider update", ctx do
    %{owner: owner, workbench_provider: provider, floor: floor} = ctx

    {:ok, provider} =
      WorkbenchProviders.update_workbench_provider(owner, provider, %{
        floor_grants: [%{floor_id: floor.id}]
      })

    for invalid <- [
          nil,
          [%{floor_id: "invalid"}],
          [%{floor_id: Ecto.UUID.generate()}],
          [%{floor_id: floor.id}, %{floor_id: floor.id}]
        ] do
      assert {:error, changeset} =
               WorkbenchProviders.update_workbench_provider(owner, provider, %{
                 name: "changed",
                 floor_grants: invalid
               })

      assert errors_on(changeset).floor_grants
    end

    assert {:ok, [%{name: "home", floor_grants: [%{floor_id: granted}]}]} =
             WorkbenchProviders.list_workbench_providers(owner)

    assert granted == floor.id
  end

  test "deleting the Floor cascades to its floor grants", ctx do
    %{owner: owner, workbench_provider: provider, floor: floor} = ctx

    {:ok, _} =
      WorkbenchProviders.update_workbench_provider(owner, provider, %{
        floor_grants: [%{floor_id: floor.id}]
      })

    {:ok, _} = Floors.delete_floor(owner, floor)
    {:ok, _} = Floors.hard_delete_floor(Scope.system(), floor.id)
    assert {:ok, [%{floor_grants: []}]} = WorkbenchProviders.list_workbench_providers(owner)
  end

  test "deleting a provider removes its floor grants", ctx do
    %{owner: owner, workbench_provider: provider, floor: floor} = ctx

    {:ok, provider} =
      WorkbenchProviders.update_workbench_provider(owner, provider, %{
        floor_grants: [%{floor_id: floor.id}]
      })

    assert {:ok, _} = WorkbenchProviders.delete_workbench_provider(owner, provider)
    assert {:ok, []} = WorkbenchProviders.list_workbench_providers(owner)
    refute Repo.exists?(Ecto.assoc(provider, :floor_grants))
  end
end
