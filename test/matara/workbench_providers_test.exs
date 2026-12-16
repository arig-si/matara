defmodule Matara.WorkbenchProvidersTest do
  use Matara.DataCase, async: true

  alias Matara.Access.Scope
  alias Matara.Floors
  alias Matara.WorkbenchProviders

  setup do
    owner = %Scope{kind: :user, role: :owner}
    {:ok, floor} = Floors.create_floor(owner, %{name: "Studio"})
    {:ok, provider} = WorkbenchProviders.register(owner, %{"name" => "home"})
    %{owner: owner, provider: provider, floor: floor}
  end

  test "only an owner can administer providers and grants", %{provider: provider, floor: floor} do
    for scope <- [%Scope{kind: :user, role: :admin}, %Scope{kind: :runtime}, Scope.system()] do
      assert {:error, :forbidden} = WorkbenchProviders.list(scope)
      assert {:error, :forbidden} = WorkbenchProviders.register(scope, %{name: "other"})
      assert {:error, :forbidden} = WorkbenchProviders.rotate_key(scope, provider.id)

      assert {:error, :forbidden} =
               WorkbenchProviders.grant_floor_access(scope, provider.id, floor.id)

      assert {:error, :forbidden} =
               WorkbenchProviders.revoke_floor_access(scope, provider.id, floor.id)

      assert {:error, :forbidden} = WorkbenchProviders.revoke(scope, provider.id)
    end
  end

  test "a provider starts with no grants and its key is only returned on issue", ctx do
    %{id: id, key: key} = ctx.provider

    assert {:ok, [%{id: ^id, name: "home", floor_ids: []} = public]} =
             WorkbenchProviders.list(ctx.owner)

    assert map_size(public) == 3
    assert {:ok, credential} = WorkbenchProviders.authenticate("home", key)
    refute WorkbenchProviders.floor_access?(credential, ctx.floor.id)
    assert :error = WorkbenchProviders.authenticate("other", key)
    assert :error = WorkbenchProviders.authenticate("home", String.duplicate("x", 43))
    assert :error = WorkbenchProviders.authenticate("home", nil)
  end

  test "registration rejects invalid and duplicate names without replacing the key", ctx do
    for name <- ["", "Bad name", "home"] do
      assert {:error, changeset} = WorkbenchProviders.register(ctx.owner, %{name: name})
      assert errors_on(changeset).name
    end

    assert {:ok, _} = WorkbenchProviders.authenticate("home", ctx.provider.key)
  end

  test "each Floor grant is independent and the last one can be removed", ctx do
    %{owner: owner, provider: provider, floor: floor} = ctx
    {:ok, other} = Floors.create_floor(owner, %{name: "Other"})
    {:ok, credential} = WorkbenchProviders.authenticate("home", provider.key)
    assert :ok = WorkbenchProviders.grant_floor_access(owner, provider.id, floor.id)
    assert :ok = WorkbenchProviders.grant_floor_access(owner, provider.id, floor.id)
    assert WorkbenchProviders.floor_access?(credential, floor.id)
    refute WorkbenchProviders.floor_access?(credential, other.id)
    assert :ok = WorkbenchProviders.grant_floor_access(owner, provider.id, other.id)
    assert :ok = WorkbenchProviders.revoke_floor_access(owner, provider.id, floor.id)
    refute WorkbenchProviders.floor_access?(credential, floor.id)
    assert WorkbenchProviders.floor_access?(credential, other.id)
    assert :ok = WorkbenchProviders.revoke_floor_access(owner, provider.id, other.id)
    refute WorkbenchProviders.floor_access?(credential, other.id)
    assert {:ok, _} = WorkbenchProviders.authenticate("home", provider.key)
  end

  test "a grant belongs to one provider even when another has the same Floor available", ctx do
    %{owner: owner, provider: home, floor: floor} = ctx
    {:ok, cloud} = WorkbenchProviders.register(owner, %{name: "cloud"})
    {:ok, home_credential} = WorkbenchProviders.authenticate(home.name, home.key)
    {:ok, cloud_credential} = WorkbenchProviders.authenticate(cloud.name, cloud.key)

    :ok = WorkbenchProviders.grant_floor_access(owner, home.id, floor.id)
    refute WorkbenchProviders.floor_access?(cloud_credential, floor.id)
    assert :error = WorkbenchProviders.authenticate(home.name, cloud.key)

    :ok = WorkbenchProviders.grant_floor_access(owner, cloud.id, floor.id)
    :ok = WorkbenchProviders.revoke_floor_access(owner, home.id, floor.id)
    refute WorkbenchProviders.floor_access?(home_credential, floor.id)
    assert WorkbenchProviders.floor_access?(cloud_credential, floor.id)

    assert {:ok, [%{name: "cloud", floor_ids: [granted]}, %{name: "home", floor_ids: []}]} =
             WorkbenchProviders.list(owner)

    assert granted == floor.id
  end

  test "rotation preserves grants but invalidates the old credential", ctx do
    %{owner: owner, provider: provider, floor: floor} = ctx
    {:ok, old} = WorkbenchProviders.authenticate("home", provider.key)
    :ok = WorkbenchProviders.grant_floor_access(owner, provider.id, floor.id)
    assert {:ok, renewed} = WorkbenchProviders.rotate_key(owner, provider.id)
    assert renewed.id == provider.id
    assert :error = WorkbenchProviders.authenticate("home", provider.key)
    refute WorkbenchProviders.floor_access?(old, floor.id)
    assert {:ok, current} = WorkbenchProviders.authenticate("home", renewed.key)
    assert WorkbenchProviders.floor_access?(current, floor.id)
  end

  test "revocation removes grants even if a provider name is reused", ctx do
    %{owner: owner, provider: provider, floor: floor} = ctx
    {:ok, old} = WorkbenchProviders.authenticate("home", provider.key)
    :ok = WorkbenchProviders.grant_floor_access(owner, provider.id, floor.id)
    assert :ok = WorkbenchProviders.revoke(owner, provider.id)
    assert {:ok, []} = WorkbenchProviders.list(owner)
    assert {:ok, replacement} = WorkbenchProviders.register(owner, %{name: "home"})
    assert :error = WorkbenchProviders.authenticate("home", provider.key)
    refute WorkbenchProviders.floor_access?(old, floor.id)
    {:ok, current} = WorkbenchProviders.authenticate("home", replacement.key)
    refute WorkbenchProviders.floor_access?(current, floor.id)
  end

  test "grants require an existing provider and active Floor", ctx do
    %{owner: owner, provider: provider, floor: floor} = ctx

    assert {:error, _} =
             WorkbenchProviders.grant_floor_access(owner, Ecto.UUID.generate(), floor.id)

    assert {:error, _} =
             WorkbenchProviders.grant_floor_access(owner, provider.id, Ecto.UUID.generate())

    assert {:error, _} = WorkbenchProviders.grant_floor_access(owner, provider.id, "invalid")
    :ok = WorkbenchProviders.grant_floor_access(owner, provider.id, floor.id)
    {:ok, credential} = WorkbenchProviders.authenticate("home", provider.key)
    {:ok, _} = Floors.delete_floor(owner, floor)
    refute WorkbenchProviders.floor_access?(credential, floor.id)
    assert {:error, _} = WorkbenchProviders.grant_floor_access(owner, provider.id, floor.id)
    {:ok, _} = Floors.hard_delete_floor(Scope.system(), floor.id)
    assert {:ok, [%{floor_ids: []}]} = WorkbenchProviders.list(owner)
  end
end
