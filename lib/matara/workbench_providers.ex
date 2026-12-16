defmodule Matara.WorkbenchProviders do
  @moduledoc "Registered Workbench Providers, their credentials and Floor grants."
  @behaviour Bodyguard.Policy

  import Matara.Access.Scope, only: [is_owner: 1]

  alias Matara.Configuration
  alias Matara.Floors
  alias Matara.Input
  alias Matara.Repo
  alias Matara.WorkbenchProviders.FloorGrant
  alias Matara.WorkbenchProviders.Queries
  alias Matara.WorkbenchProviders.WorkbenchProvider

  @impl true
  def authorize(:manage_providers, scope, _) when is_owner(scope), do: true
  def authorize(_, _, _), do: false

  def list(scope) do
    with :ok <- authorize_owner(scope), do: {:ok, Queries.list_providers()}
  end

  def register(scope, attrs) do
    with :ok <- authorize_owner(scope), do: issue_key(WorkbenchProvider.registration(attrs))
  end

  def rotate_key(scope, id) do
    with :ok <- authorize_owner(scope),
         {:ok, provider} <- Repo.fetch(WorkbenchProvider, id),
         do: issue_key(provider)
  end

  def revoke(scope, id) do
    with :ok <- authorize_owner(scope),
         {:ok, provider} <- Repo.fetch(WorkbenchProvider, id),
         {:ok, _} <- Repo.delete(provider),
         do: :ok
  end

  def grant_floor_access(scope, provider_id, floor_id) do
    with :ok <- authorize_owner(scope),
         grant = FloorGrant.changeset(provider_id, floor_id),
         {:ok, _} <- Repo.insert(grant, on_conflict: :nothing),
         do: :ok
  end

  def revoke_floor_access(scope, provider_id, floor_id) do
    with :ok <- authorize_owner(scope),
         {:ok, provider_id} <- Input.parse_uuid(provider_id),
         {:ok, floor_id} <- Input.parse_uuid(floor_id) do
      Repo.delete_all(Queries.floor_grant(provider_id, floor_id))
      :ok
    else
      :error -> {:error, :not_found}
      error -> error
    end
  end

  def authenticate(name, key) when is_binary(key) and byte_size(key) == 43 do
    with true <- Configuration.key?(name),
         id when not is_nil(id) <- Queries.credential_id(name, WorkbenchProvider.digest(key)) do
      {:ok, id}
    else
      _ -> :error
    end
  end

  def authenticate(_, _), do: :error

  def floor_access?(credential_id, floor_id) do
    Queries.granted?(credential_id, floor_id) and Floors.floor_exists?(floor_id)
  end

  defp authorize_owner(scope), do: Bodyguard.permit(__MODULE__, :manage_providers, scope)

  defp issue_key(provider) do
    {changeset, key} = WorkbenchProvider.issue_key(provider)

    with {:ok, saved} <- Repo.insert_or_update(changeset) do
      {:ok, %{id: saved.id, name: saved.name, key: key}}
    end
  end
end
