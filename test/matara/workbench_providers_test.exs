defmodule Matara.WorkbenchProvidersTest do
  use Matara.DataCase, async: true

  alias Matara.Access.AccessToken
  alias Matara.Access.Principal
  alias Matara.Access.Scope
  alias Matara.Access.Tokens
  alias Matara.CrossContext
  alias Matara.Floors
  alias Matara.WorkbenchProviders
  alias Matara.WorkbenchProviders.WorkbenchProvider

  setup do
    owner = %Scope{kind: :user, role: :owner}
    {:ok, floor} = Floors.create_floor(owner, %{name: "Studio"})

    {:ok, registration} =
      WorkbenchProviders.register_workbench_provider(owner, %{"name" => "home"})

    Map.merge(registration, %{owner: owner, floor: floor})
  end

  test "only an owner can administer Workbench Providers", %{workbench_provider: provider} do
    for scope <- [%Scope{kind: :user, role: :admin}, %Scope{kind: :runtime}, Scope.system()] do
      assert {:error, :forbidden} = WorkbenchProviders.list_workbench_providers(scope)

      assert {:error, :forbidden} =
               WorkbenchProviders.register_workbench_provider(scope, %{name: "other"})

      assert {:error, :forbidden} =
               WorkbenchProviders.update_workbench_provider(scope, provider, %{floor_grants: []})

      assert {:error, :forbidden} =
               WorkbenchProviders.rotate_workbench_provider_token(scope, provider)

      assert {:error, :forbidden} = WorkbenchProviders.delete_workbench_provider(scope, provider)
    end
  end

  test "the shared access token identifies one provider and grants no other API access", ctx do
    %{workbench_provider: provider, access_token: %{id: token_id, token: raw}} = ctx

    assert {:ok, [%WorkbenchProvider{floor_grants: []}]} =
             WorkbenchProviders.list_workbench_providers(ctx.owner)

    assert {:ok, token} = Tokens.fetch_by_raw(raw)
    assert token.principal == %Principal{kind: "workbench_provider", id: provider.id}
    assert {:ok, ^token_id} = WorkbenchProviders.authenticate_workbench_provider("home", raw)
    assert :error = WorkbenchProviders.authenticate_workbench_provider("other", raw)
    assert :error = WorkbenchProviders.authenticate_workbench_provider("home", nil)
    refute WorkbenchProviders.floor_access?(token_id, ctx.floor.id)
    assert {:error, _} = CrossContext.authenticate_token(raw)
    assert {:error, _} = CrossContext.authenticate_runtime_token(raw)

    {:ok, runtime} = Tokens.create(%AccessToken{principal: %Principal{kind: "runtime", id: ""}})
    assert :error = WorkbenchProviders.authenticate_workbench_provider("home", runtime.token)
    refute WorkbenchProviders.floor_access?(runtime.id, ctx.floor.id)
  end

  test "invalid and duplicate names do not replace the token", ctx do
    for name <- ["", "Bad name", "home"] do
      assert {:error, changeset} =
               WorkbenchProviders.register_workbench_provider(ctx.owner, %{name: name})

      assert errors_on(changeset).name
    end

    assert {:ok, _} =
             WorkbenchProviders.authenticate_workbench_provider("home", ctx.access_token.token)
  end

  test "update replaces floor_grants, omission preserves them and an empty list clears them",
       ctx do
    %{owner: owner, workbench_provider: provider, floor: studio, access_token: token} = ctx
    {:ok, other} = Floors.create_floor(owner, %{name: "Other"})

    assert {:ok, provider} =
             WorkbenchProviders.update_workbench_provider(owner, provider, %{
               "floor_grants" => [%{"floor_id" => studio.id}, %{"floor_id" => other.id}]
             })

    assert WorkbenchProviders.floor_access?(token.id, studio.id)
    assert WorkbenchProviders.floor_access?(token.id, other.id)

    assert {:ok, provider} =
             WorkbenchProviders.update_workbench_provider(owner, provider, %{
               floor_grants: [%{floor_id: other.id}]
             })

    refute WorkbenchProviders.floor_access?(token.id, studio.id)
    assert WorkbenchProviders.floor_access?(token.id, other.id)

    assert {:ok, provider} =
             WorkbenchProviders.update_workbench_provider(owner, provider, %{name: "studio"})

    assert WorkbenchProviders.floor_access?(token.id, other.id)
    assert {:ok, _} = WorkbenchProviders.authenticate_workbench_provider("studio", token.token)

    assert {:ok, %{floor_grants: []}} =
             WorkbenchProviders.update_workbench_provider(owner, provider, %{floor_grants: []})

    refute WorkbenchProviders.floor_access?(token.id, other.id)
  end

  test "registration accepts floor_grants and updates affect only that provider", ctx do
    %{owner: owner, workbench_provider: home, floor: floor} = ctx
    attrs = %{name: "cloud", floor_grants: [%{floor_id: floor.id}]}

    {:ok, %{access_token: cloud_token}} =
      WorkbenchProviders.register_workbench_provider(owner, attrs)

    assert WorkbenchProviders.floor_access?(cloud_token.id, floor.id)
    refute WorkbenchProviders.floor_access?(ctx.access_token.id, floor.id)

    {:ok, home} =
      WorkbenchProviders.update_workbench_provider(owner, home, Map.take(attrs, [:floor_grants]))

    {:ok, _} = WorkbenchProviders.update_workbench_provider(owner, home, %{floor_grants: []})
    assert WorkbenchProviders.floor_access?(cloud_token.id, floor.id)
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
    %{owner: owner, workbench_provider: provider, floor: floor, access_token: token} = ctx

    {:ok, _} =
      WorkbenchProviders.update_workbench_provider(owner, provider, %{
        floor_grants: [%{floor_id: floor.id}]
      })

    {:ok, _} = Floors.delete_floor(owner, floor)
    {:ok, _} = Floors.hard_delete_floor(Scope.system(), floor.id)
    refute WorkbenchProviders.floor_access?(token.id, floor.id)
    assert {:ok, [%{floor_grants: []}]} = WorkbenchProviders.list_workbench_providers(owner)
  end

  test "rotation keeps Floor grants and revokes the previous access token", ctx do
    %{owner: owner, workbench_provider: provider, access_token: old, floor: floor} = ctx

    {:ok, provider} =
      WorkbenchProviders.update_workbench_provider(owner, provider, %{
        floor_grants: [%{floor_id: floor.id}]
      })

    assert {:ok, current} = WorkbenchProviders.rotate_workbench_provider_token(owner, provider)
    assert {:error, :not_found} = Tokens.fetch_by_raw(old.token)
    refute WorkbenchProviders.floor_access?(old.id, floor.id)
    assert WorkbenchProviders.floor_access?(current.id, floor.id)
  end

  test "deletion revokes the access token and reusing the name gives no grants", ctx do
    %{owner: owner, workbench_provider: provider, access_token: old, floor: floor} = ctx

    {:ok, provider} =
      WorkbenchProviders.update_workbench_provider(owner, provider, %{
        floor_grants: [%{floor_id: floor.id}]
      })

    assert {:ok, _} = WorkbenchProviders.delete_workbench_provider(owner, provider)
    assert {:error, :not_found} = Tokens.fetch_by_raw(old.token)

    assert {:error, :not_found} =
             WorkbenchProviders.rotate_workbench_provider_token(owner, provider)

    {:ok, replacement} = WorkbenchProviders.register_workbench_provider(owner, %{name: "home"})
    refute WorkbenchProviders.floor_access?(replacement.access_token.id, floor.id)
  end
end
