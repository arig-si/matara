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
    with :ok <- authorize_owner(scope) do
      {:ok,
       Repo.all(
         from provider in WorkbenchProvider, order_by: provider.name, preload: [:floor_grants]
       )}
    end
  end

  def create_workbench_provider(scope, attrs) do
    with :ok <- authorize_owner(scope) do
      %WorkbenchProvider{}
      |> WorkbenchProvider.changeset(attrs)
      |> Repo.insert()
    end
  end

  def update_workbench_provider(scope, %WorkbenchProvider{} = provider, attrs) do
    with :ok <- authorize_owner(scope) do
      provider
      |> Repo.preload(:floor_grants)
      |> WorkbenchProvider.changeset(attrs)
      |> Repo.update()
    end
  end

  def delete_workbench_provider(scope, %WorkbenchProvider{} = provider) do
    with :ok <- authorize_owner(scope), do: Repo.delete(provider)
  end

  defp authorize_owner(scope),
    do: Bodyguard.permit(__MODULE__, :manage_workbench_providers, scope)
end
