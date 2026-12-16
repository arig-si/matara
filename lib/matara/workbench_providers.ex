defmodule Matara.WorkbenchProviders do
  @moduledoc "Registered Workbench Providers and their Floor grants."
  @behaviour Bodyguard.Policy

  import Ecto.Query
  import Matara.Access.Scope, only: [is_owner: 1]

  alias Matara.Repo
  alias Matara.WorkbenchProviders.Credentials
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

  def register_workbench_provider(scope, attrs) do
    with :ok <- authorize_owner(scope) do
      Repo.transact(fn ->
        changeset = WorkbenchProvider.changeset(%WorkbenchProvider{}, attrs)

        with {:ok, provider} <- Repo.insert(changeset),
             {:ok, token} <- Credentials.issue(provider) do
          {:ok, %{workbench_provider: provider, access_token: token}}
        end
      end)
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

  def rotate_workbench_provider_token(scope, %WorkbenchProvider{} = provider) do
    with :ok <- authorize_owner(scope), do: Credentials.rotate(provider)
  end

  def delete_workbench_provider(scope, %WorkbenchProvider{} = provider) do
    with :ok <- authorize_owner(scope), do: Credentials.revoke_and_delete(provider)
  end

  defdelegate authenticate_workbench_provider(name, token), to: Credentials, as: :authenticate
  defdelegate floor_access?(token_id, floor_id), to: Credentials

  defp authorize_owner(scope),
    do: Bodyguard.permit(__MODULE__, :manage_workbench_providers, scope)
end
