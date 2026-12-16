defmodule Matara.WorkbenchProviders do
  @moduledoc "Workbench Providers and their Floor grants."
  @behaviour Bodyguard.Policy

  import Ecto.Query
  import Matara.Access.Scope, only: [is_owner: 1]

  alias Matara.Repo
  alias Matara.WorkbenchProviders.WorkbenchProvider

  @impl true
  def authorize(:manage_workbench_providers, scope, _) when is_owner(scope), do: true
  def authorize(_, _, _), do: false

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
    with :ok <- Bodyguard.permit(__MODULE__, :manage_workbench_providers, scope),
         do: Repo.delete(workbench_provider)
  end

  def change_workbench_provider(scope, %WorkbenchProvider{} = workbench_provider, attrs \\ %{}) do
    with :ok <- Bodyguard.permit(__MODULE__, :manage_workbench_providers, scope) do
      workbench_provider
      |> Repo.preload(:floor_grants)
      |> WorkbenchProvider.changeset(attrs)
    end
  end
end
