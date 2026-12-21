defmodule Matara.WorkbenchProvidersTest do
  use Matara.DataCase, async: true

  import Matara.WorkbenchProvidersFixtures

  alias Matara.Access.Scope
  alias Matara.Access.Tokens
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

    test "delete_workbench_provider/2 revokes only the workbench_provider's tokens" do
      workbench_provider = workbench_provider_fixture(@owner)
      other = workbench_provider_fixture(@owner)

      tokens =
        for name <- ["home-gpu", "laptop"],
            do: token_fixture(workbench_provider, name)

      kept = token_fixture(other, "home-gpu")

      assert {:ok, _} = WorkbenchProviders.delete_workbench_provider(@owner, workbench_provider)
      assert %{success: 1} = Oban.drain_queue(queue: :default, with_safety: false)

      for token <- tokens, do: assert(Tokens.fetch(token.id) == {:error, :not_found})
      assert {:ok, _} = Tokens.fetch(kept.id)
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
      end
    end
  end

  describe "connections" do
    setup do
      provider = workbench_provider_fixture(@owner)
      %{provider: provider, token: token_fixture(provider, "home-gpu")}
    end

    test "authenticate_workbench_provider/1 names the provider and the token", ctx do
      assert {:ok, id, token_id} =
               WorkbenchProviders.authenticate_workbench_provider(ctx.token.token)

      assert id == ctx.provider.id
      assert token_id == ctx.token.id
    end

    test "authenticate_workbench_provider/1 refuses unknown tokens and deleted providers", ctx do
      assert {:error, :unauthenticated} =
               WorkbenchProviders.authenticate_workbench_provider("nope")

      {:ok, _} = WorkbenchProviders.delete_workbench_provider(@owner, ctx.provider)

      assert {:error, :unauthenticated} =
               WorkbenchProviders.authenticate_workbench_provider(ctx.token.token)
    end

    test "connect_workbench_provider/2 connects until the connection process ends", ctx do
      refute connected?(ctx.provider)
      connection = connect(ctx)
      assert connected?(ctx.provider)

      disconnect(connection)
      refute connected?(ctx.provider)
    end

    test "a later connection replaces the earlier one", ctx do
      first = connect(ctx)
      second = connect(ctx)

      assert_receive {^first, :connection_replaced}
      refute_receive {^second, _}
      assert connected?(ctx.provider)
    end

    test "disconnect_workbench_provider/1 of a replaced connection keeps the new one", ctx do
      first = connect(ctx)
      _second = connect(ctx)

      disconnect(first)
      assert connected?(ctx.provider)
    end

    test "deleting the provider tells its connection", ctx do
      connection = connect(ctx)
      {:ok, _} = WorkbenchProviders.delete_workbench_provider(@owner, ctx.provider)

      assert_receive {^connection, :workbench_provider_deleted}
    end

    test "connect_workbench_provider/2 refuses a revoked token or a deleted provider", ctx do
      other = token_fixture(ctx.provider, "laptop")
      {:ok, _} = WorkbenchProviders.delete_workbench_provider_token(@owner, access_token(other))

      assert {:error, :unauthenticated} =
               WorkbenchProviders.connect_workbench_provider(ctx.provider.id, other.id)

      {:ok, _} = WorkbenchProviders.delete_workbench_provider(@owner, ctx.provider)

      assert {:error, :unauthenticated} =
               WorkbenchProviders.connect_workbench_provider(ctx.provider.id, ctx.token.id)
    end

    test "revoking a token tells the processes subscribed to it", ctx do
      Tokens.subscribe(ctx.token.id)

      {:ok, _} =
        WorkbenchProviders.delete_workbench_provider_token(@owner, access_token(ctx.token))

      assert_receive :token_revoked
    end

    test "list and get say which providers are connected", ctx do
      other = workbench_provider_fixture(@owner)
      connect(ctx)

      connected =
        Map.new(WorkbenchProviders.list_workbench_providers(@owner), &{&1.id, &1.connected})

      assert connected == %{ctx.provider.id => true, other.id => false}

      assert WorkbenchProviders.get_workbench_provider!(@owner, ctx.provider.id).connected
      refute WorkbenchProviders.get_workbench_provider!(@owner, other.id).connected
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
      {:ok, other} = Floors.create_floor(@owner, %{name: "Ungranted"})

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

  defp connect(%{provider: provider, token: token}) do
    test_pid = self()

    {:ok, pid} =
      Task.start_link(fn ->
        {:ok, _} = WorkbenchProviders.connect_workbench_provider(provider.id, token.id)
        send(test_pid, {self(), :connected})
        relay(test_pid, provider.id)
      end)

    assert_receive {^pid, :connected}
    pid
  end

  defp relay(test_pid, id) do
    receive do
      :disconnect ->
        WorkbenchProviders.disconnect_workbench_provider(id)
        send(test_pid, {self(), :disconnected})

      message ->
        send(test_pid, {self(), message})
        relay(test_pid, id)
    end
  end

  defp disconnect(pid) do
    send(pid, :disconnect)
    assert_receive {^pid, :disconnected}
  end

  defp connected?(provider),
    do: WorkbenchProviders.get_workbench_provider!(@owner, provider.id).connected

  defp access_token(%{id: id}) do
    {:ok, token} = Tokens.fetch(id)
    token
  end

  defp token_fixture(workbench_provider, name) do
    {:ok, token} =
      WorkbenchProviders.create_workbench_provider_token(@owner, workbench_provider, %{
        "name" => name
      })

    token
  end
end
