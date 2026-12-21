defmodule Matara.WorkbenchProviders do
  @moduledoc "Workbench Providers and their Floor grants."
  @behaviour Bodyguard.Policy

  import Ecto.Query
  import Matara.Access.Scope, only: [is_owner: 1]

  alias Matara.Access.AccessToken
  alias Matara.Access.Tokens
  alias Matara.Input
  alias Matara.Repo
  alias Matara.WorkbenchProviders.Connections
  alias Matara.WorkbenchProviders.WorkbenchProvider
  alias Matara.WorkbenchProviders.WorkbenchProviderPrincipal
  alias Matara.WorkbenchProviders.WorkbenchProviderToken
  alias Matara.WorkbenchProviders.Workers.TokenCleanup

  @impl true
  def authorize(:manage_workbench_providers, scope, _) when is_owner(scope), do: true
  def authorize(_, _, _), do: false

  defdelegate parse_workbench_provider_principal(principal),
    to: WorkbenchProviderPrincipal,
    as: :from_principal

  def authenticate_workbench_provider(raw) do
    with {:ok, token} <- Tokens.fetch_by_raw(raw),
         {:ok, %{workbench_provider_id: id}} <-
           parse_workbench_provider_principal(token.principal),
         %WorkbenchProvider{} <- Repo.get(WorkbenchProvider, id) do
      {:ok, id, token.id}
    else
      _ -> {:error, :unauthenticated}
    end
  end

  def connect_workbench_provider(id, token_id) do
    with {:ok, _workbench_provider} <- fetch_connectable(id, token_id),
         :ok <- Connections.register(id) do
      with {:error, _reason} = error <- fetch_connectable(id, token_id) do
        Connections.unregister(id)
        error
      end
    end
  end

  defdelegate subscribe_to_token_revocation(token_id), to: Tokens, as: :subscribe
  defdelegate disconnect_workbench_provider(id), to: Connections, as: :unregister

  def list_workbench_providers(scope) do
    with :ok <- Bodyguard.permit(__MODULE__, :manage_workbench_providers, scope) do
      providers =
        Repo.all(
          from provider in WorkbenchProvider, order_by: provider.name, preload: [:floor_grants]
        )

      Enum.map(providers, &mark_connected/1)
    end
  end

  def get_workbench_provider!(scope, id) do
    Bodyguard.permit!(__MODULE__, :manage_workbench_providers, scope)

    WorkbenchProvider
    |> Repo.get!(id)
    |> Repo.preload(:floor_grants)
    |> mark_connected()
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
         {:ok, deleted} <- delete_and_schedule_cleanup(workbench_provider) do
      Connections.close(deleted.id, :workbench_provider_deleted)
      {:ok, deleted}
    end
  end

  def list_workbench_provider_tokens(scope, %WorkbenchProvider{} = workbench_provider) do
    with :ok <- Bodyguard.permit(__MODULE__, :manage_workbench_providers, scope),
         do:
           Enum.map(
             Tokens.list_for(principal(workbench_provider)),
             &WorkbenchProviderToken.from_access_token/1
           )
  end

  def create_workbench_provider_token(scope, %WorkbenchProvider{} = workbench_provider, attrs) do
    with :ok <- Bodyguard.permit(__MODULE__, :manage_workbench_providers, scope),
         {:ok, %{name: name}} <- Input.parse_input(attrs, name: {:nonempty_string, 200}) do
      with {:ok, token} <-
             Tokens.create(%AccessToken{principal: principal(workbench_provider), name: name}),
           do: {:ok, WorkbenchProviderToken.from_access_token(token)}
    end
  end

  def delete_workbench_provider_token(scope, %AccessToken{} = token) do
    with :ok <- Bodyguard.permit(__MODULE__, :manage_workbench_providers, scope),
         :ok <- Tokens.delete(token.id) do
      Tokens.notify_revoked(token.id)
      {:ok, token}
    end
  end

  defp fetch_connectable(id, token_id) do
    with {:ok, _token} <- Tokens.fetch(token_id),
         %WorkbenchProvider{} = workbench_provider <- Repo.get(WorkbenchProvider, id) do
      {:ok, workbench_provider}
    else
      _ -> {:error, :unauthenticated}
    end
  end

  defp delete_and_schedule_cleanup(workbench_provider) do
    Repo.transact(fn ->
      with {:ok, deleted} <- Repo.delete(workbench_provider),
           {:ok, _job} <- TokenCleanup.enqueue(deleted.id) do
        {:ok, deleted}
      end
    end)
  end

  defp mark_connected(%WorkbenchProvider{} = provider),
    do: %{provider | connected: Connections.connected?(provider.id)}

  defp principal(%WorkbenchProvider{id: id}),
    do:
      WorkbenchProviderPrincipal.to_principal(%WorkbenchProviderPrincipal{
        workbench_provider_id: id
      })
end
