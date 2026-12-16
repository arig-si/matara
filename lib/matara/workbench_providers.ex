defmodule Matara.WorkbenchProviders do
  @moduledoc "Workbench Providers and their Floor grants."
  @behaviour Bodyguard.Policy

  import Ecto.Query
  import Matara.Access.Scope, only: [is_owner: 1]

  alias Matara.Access.AccessToken
  alias Matara.Access.Tokens
  alias Matara.Input
  alias Matara.Repo
  alias Matara.WorkbenchProviders.WorkbenchProvider
  alias Matara.WorkbenchProviders.WorkbenchProviderPrincipal
  alias Matara.WorkbenchProviders.Workers.TokenCleanup

  @impl true
  def authorize(:manage_workbench_providers, scope, _) when is_owner(scope), do: true
  def authorize(_, _, _), do: false

  defdelegate parse_workbench_provider_principal(principal),
    to: WorkbenchProviderPrincipal,
    as: :from_principal

  def list_workbench_providers(scope) do
    with :ok <- Bodyguard.permit(__MODULE__, :manage_workbench_providers, scope) do
      Repo.all(
        from provider in WorkbenchProvider, order_by: provider.name, preload: [:floor_grants]
      )
    end
  end

  def get_workbench_provider!(scope, id) do
    Bodyguard.permit!(__MODULE__, :manage_workbench_providers, scope)

    WorkbenchProvider
    |> Repo.get_uuid!(id)
    |> Repo.preload(:floor_grants)
  end

  def create_workbench_provider(scope, attrs) do
    with :ok <- Bodyguard.permit(__MODULE__, :manage_workbench_providers, scope) do
      %WorkbenchProvider{floor_grants: []}
      |> WorkbenchProvider.changeset(attrs)
      |> Repo.insert()
    end
  end

  def update_workbench_provider(scope, %WorkbenchProvider{} = workbench_provider, attrs) do
    with :ok <- Bodyguard.permit(__MODULE__, :manage_workbench_providers, scope) do
      workbench_provider
      |> Repo.preload(:floor_grants)
      |> WorkbenchProvider.changeset(attrs)
      |> Repo.update()
    end
  end

  def delete_workbench_provider(scope, %WorkbenchProvider{} = workbench_provider) do
    with :ok <- Bodyguard.permit(__MODULE__, :manage_workbench_providers, scope) do
      Repo.transact(fn ->
        with {:ok, deleted} <- Repo.delete(workbench_provider),
             {:ok, _job} <- TokenCleanup.enqueue(deleted.id) do
          {:ok, deleted}
        end
      end)
    end
  end

  def list_workbench_provider_tokens(scope, %WorkbenchProvider{} = workbench_provider) do
    with :ok <- Bodyguard.permit(__MODULE__, :manage_workbench_providers, scope),
         do: Tokens.list_for(principal(workbench_provider))
  end

  def create_workbench_provider_token(scope, %WorkbenchProvider{} = workbench_provider, attrs) do
    with :ok <- Bodyguard.permit(__MODULE__, :manage_workbench_providers, scope),
         {:ok, %{name: name}} <- Input.parse_input(attrs, name: {:nonempty_string, 200}) do
      Tokens.create(%AccessToken{principal: principal(workbench_provider), name: name})
    end
  end

  def delete_workbench_provider_token(scope, %AccessToken{} = token) do
    with :ok <- Bodyguard.permit(__MODULE__, :manage_workbench_providers, scope),
         :ok <- Tokens.delete(token.id),
         do: {:ok, token}
  end

  def change_workbench_provider(scope, %WorkbenchProvider{} = workbench_provider, attrs \\ %{}) do
    with :ok <- Bodyguard.permit(__MODULE__, :manage_workbench_providers, scope) do
      workbench_provider
      |> Repo.preload(:floor_grants)
      |> WorkbenchProvider.changeset(attrs)
    end
  end

  defp principal(%WorkbenchProvider{id: id}),
    do:
      WorkbenchProviderPrincipal.to_principal(%WorkbenchProviderPrincipal{
        workbench_provider_id: id
      })
end
