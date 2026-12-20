defmodule Matara.Floors.UseCases.SecretsTest do
  use Matara.DataCase, async: false

  alias Matara.AcceptanceFixtures
  alias Matara.Access.Scope
  alias Matara.Accounts
  alias Matara.ByID
  alias Matara.CrossContext
  alias Matara.Floors
  alias Matara.Floors.Secret
  alias Matara.Revisions
  alias Matara.Work

  @crm_token %{"secret" => "crm-token"}

  setup do
    owner = Accounts.scope_for_user(AcceptanceFixtures.user(:owner))
    {:ok, floor} = CrossContext.create_floor(owner, %{"name" => "Sales Floor"})
    %{owner: owner, floor: floor.id}
  end

  describe "list_secrets/3" do
    test "lists in ASCII order with exclusive validated cursors", %{owner: owner, floor: floor} do
      for name <- ["crm0", "crm-token", "crm"],
          do: {:ok, _} = Floors.set_secret(owner, floor, name, "Bearer fixture")

      assert {:ok, %{data: [%{name: "crm"}, %{name: "crm-token"}], next_after: "crm-token"}} =
               Floors.list_secrets(owner, floor, %{"limit" => "2"})

      assert {:ok, %{data: [%{name: "crm0"}], next_after: nil}} =
               Floors.list_secrets(owner, floor, %{"after" => "crm-token"})

      assert {:error, changeset} =
               Floors.list_secrets(owner, floor, %{"after" => "CRM", "limit" => "101"})

      assert %{after: _, limit: _} = errors_on(changeset)
    end
  end

  describe "set_secret/4" do
    test "with an invalid value returns an error without the value", %{owner: owner, floor: floor} do
      sentinel = "Bearer crm fixture private value"

      for value <- [
            sentinel <> "\n",
            sentinel <> "\u007f",
            " " <> sentinel,
            sentinel <> "\t",
            sentinel <> "é",
            String.duplicate("x", 8193),
            ""
          ] do
        assert {:error, changeset} = Floors.set_secret(owner, floor, "crm-token", value)
        assert %{value: [_]} = errors_on(changeset)
        refute inspect(changeset) =~ sentinel
      end

      assert {:ok, %{data: []}} = Floors.list_secrets(owner, floor, %{})
    end

    test "with an invalid name returns an error", %{owner: owner, floor: floor} do
      assert {:error, changeset} = Floors.set_secret(owner, floor, "CRM", "Bearer fixture")
      assert %{name: [_]} = errors_on(changeset)
    end
  end

  describe "resolve_secret_headers/2" do
    setup %{owner: owner} do
      {:ok, other} = CrossContext.create_floor(owner, %{"name" => "Other Floor"})
      %{other: other.id, headers: %{"X-Tenant" => "acme", "Authorization" => @crm_token}}
    end

    test "resolves this Floor's current value from stored ciphertext", ctx do
      value = "Bearer crm\tfixture"
      {:ok, _} = Floors.set_secret(ctx.owner, ctx.floor, "crm-token", value)

      secret = Repo.get_by!(Secret, floor_id: ctx.floor, name: "crm-token")
      refute secret.ciphertext =~ value
      refute inspect(secret) =~ secret.ciphertext

      assert {:ok, [{"authorization", ^value}, {"x-tenant", "acme"}]} =
               Floors.resolve_secret_headers(ctx.floor, ctx.headers)

      {:ok, _} = Floors.set_secret(ctx.owner, ctx.floor, "crm-token", "Bearer replacement")

      assert {:ok, [{"authorization", "Bearer replacement"}, {"x-tenant", "acme"}]} =
               Floors.resolve_secret_headers(ctx.floor, ctx.headers)
    end

    test "names the first missing secret of another Floor", ctx do
      {:ok, _} = Floors.set_secret(ctx.owner, ctx.floor, "crm-token", "Bearer fixture")
      headers = Map.put(ctx.headers, "X-Other", %{"secret" => "crm-z-token"})

      assert {:error, {:missing_secret, "crm-token"}} =
               Floors.resolve_secret_headers(ctx.other, headers)
    end

    test "with unreadable ciphertext returns secret_unavailable", ctx do
      {:ok, _} = Floors.set_secret(ctx.owner, ctx.floor, "crm-token", "Bearer fixture")
      Repo.update_all(Secret, set: [ciphertext: "corrupt"])

      assert {:error, :secret_unavailable} =
               Floors.resolve_secret_headers(ctx.floor, ctx.headers)

      assert {:ok, [{"x-tenant", "acme"}]} =
               Floors.resolve_secret_headers(ctx.floor, %{"X-Tenant" => "acme"})
    end
  end

  describe "secrets key" do
    setup %{owner: owner, floor: floor} do
      {:ok, _} = Floors.set_secret(owner, floor, "crm-token", "Bearer keyed")
      original = Application.fetch_env!(:matara, :secrets_key)
      endpoint = Application.fetch_env!(:matara, MataraWeb.Endpoint)

      on_exit(fn ->
        Application.put_env(:matara, :secrets_key, original)
        Application.put_env(:matara, MataraWeb.Endpoint, endpoint)
      end)

      %{endpoint: endpoint, headers: %{"Authorization" => @crm_token}}
    end

    test "rotating SECRET_KEY_BASE leaves stored secrets readable", ctx do
      rotated = Keyword.put(ctx.endpoint, :secret_key_base, String.duplicate("rotated-", 12))
      Application.put_env(:matara, MataraWeb.Endpoint, rotated)

      assert {:ok, [{"authorization", "Bearer keyed"}]} =
               Floors.resolve_secret_headers(ctx.floor, ctx.headers)
    end

    test "a wrong key gives secret_unavailable and no value", ctx do
      Application.put_env(:matara, :secrets_key, String.duplicate("w", 40))
      assert {:error, :secret_unavailable} = Floors.resolve_secret_headers(ctx.floor, ctx.headers)
    end
  end

  defp rules_scopes(%{tmp_dir: dir}) do
    previous = System.get_env("MATARA_DATA_DIR")
    System.put_env("MATARA_DATA_DIR", Path.join(dir, "data"))

    on_exit(fn ->
      if previous,
        do: System.put_env("MATARA_DATA_DIR", previous),
        else: System.delete_env("MATARA_DATA_DIR")
    end)

    owner = Accounts.scope_for_user(AcceptanceFixtures.user(:owner))
    admin = Accounts.scope_for_user(AcceptanceFixtures.user(:admin))
    member = Accounts.scope_for_user(AcceptanceFixtures.user(:member))
    viewer = Accounts.scope_for_user(AcceptanceFixtures.user(:viewer))
    {:ok, floor} = CrossContext.create_floor(owner, %{"name" => "Rules"})
    {:ok, %{data: [group]}} = Revisions.list_groups(owner, floor.default_revision_id, %{})

    attrs = %{"group_id" => group.id, "name" => "build"}
    {:ok, _station} = ByID.create_station(owner, floor.default_revision_id, attrs)

    order = %{
      "floor_id" => floor.id,
      "title" => "Delivery",
      "request" => "Prepare the delivery",
      "budget_nano" => 100
    }

    {:ok, %{root_work_item_id: item}, _version} = Work.submit_work_order(member, order)

    {:ok, %{token: token}} =
      mint_worker_token(to_string(item))

    {:ok, runner} = CrossContext.authenticate_token(token)

    %{
      owner: owner,
      admin: admin,
      member: member,
      viewer: viewer,
      runner: runner,
      system: Scope.system(),
      floor: floor.id,
      dir: dir
    }
  end

  describe "Secrets" do
    @describetag :tmp_dir
    setup :rules_scopes

    test "users list secrets", ctx do
      assert {:ok, %{data: []}} = Floors.list_secrets(ctx.viewer, ctx.floor, %{})
      assert {:error, :forbidden} = Floors.list_secrets(ctx.runner, ctx.floor, %{})
      assert {:error, :forbidden} = Floors.list_secrets(ctx.system, ctx.floor, %{})
    end

    test "only the owner sets and deletes secrets", ctx do
      assert {:ok, _} = Floors.set_secret(ctx.owner, ctx.floor, "token", "value")
      secret = Floors.get_secret!(ctx.admin, ctx.floor, "token")
      assert {:error, :forbidden} = Floors.delete_secret(ctx.admin, secret)
      assert {:ok, _} = ByID.delete_secret(ctx.owner, ctx.floor, "token")
      assert {:error, :forbidden} = Floors.set_secret(ctx.admin, ctx.floor, "token", "value")
      assert {:error, :forbidden} = Floors.set_secret(ctx.runner, ctx.floor, "token", "value")
      assert {:error, :forbidden} = Floors.set_secret(ctx.system, ctx.floor, "token", "value")
    end
  end
end
