defmodule Matara.WorkbenchProviders do
  @moduledoc "Workbench Providers and their Floor grants."
  @behaviour Bodyguard.Policy

  import Ecto.Query

  alias Matara.Access
  alias Matara.Access.AccessToken
  alias Matara.Access.Scope
  alias Matara.Access.Tokens
  alias Matara.Input
  alias Matara.Repo
  alias Matara.WorkbenchProviders.Calls
  alias Matara.WorkbenchProviders.Command
  alias Matara.WorkbenchProviders.Connections
  alias Matara.WorkbenchProviders.Events
  alias Matara.WorkbenchProviders.FileRead
  alias Matara.WorkbenchProviders.FileWrite
  alias Matara.WorkbenchProviders.Presence
  alias Matara.WorkbenchProviders.WorkbenchProvider
  alias Matara.WorkbenchProviders.WorkbenchProviderPrincipal
  alias Matara.WorkbenchProviders.WorkbenchProviderToken
  alias Matara.WorkbenchProviders.Workers.TokenCleanup

  defdelegate authorize(action, scope, params), to: Matara.WorkbenchProviders.Policy

  defdelegate parse_workbench_provider_principal(principal),
    to: WorkbenchProviderPrincipal,
    as: :from_principal

  def authenticate_workbench_provider(raw) do
    with {:ok, token} <- Tokens.fetch_by_raw(raw),
         true <- Access.valid_token?(token),
         {:ok, %{workbench_provider_id: id}} <-
           parse_workbench_provider_principal(token.principal),
         %WorkbenchProvider{} = provider <- Repo.get(WorkbenchProvider, id) do
      {:ok, provider, token.id}
    else
      _ -> {:error, :unauthenticated}
    end
  end

  defdelegate subscribe_to_token_revocation(token_id), to: Tokens, as: :subscribe

  def subscribe_to_workbench_provider_deletion(id),
    do: Phoenix.PubSub.subscribe(Matara.PubSub, topic(id))

  def connect_workbench_provider(id) do
    :ok = Connections.register(id)
    :ok = Presence.watch(id)
    Events.publish(id, :connected)
    :ok
  end

  def disconnect_workbench_provider(id) do
    Connections.unregister(id)
    :ok
  end

  defdelegate subscribe_to_workbench_provider(id), to: Events, as: :subscribe
  defdelegate subscribe_to_workbench_providers(), to: Events, as: :subscribe_to_all
  defdelegate subscribe_to_agent(id, workbench_id), to: Events, as: :subscribe_to_agent

  def publish_workbench_provider_event(id, event) do
    if Connections.whereis(id) == self(), do: Events.publish(id, event)
    :ok
  end

  defdelegate store_offers(id, offers), to: Presence, as: :put_offers

  def workbench_provider_exists?(%Scope{}, id),
    do: Repo.exists?(from(p in WorkbenchProvider, where: p.id == ^id))

  def list_connected_offers(%Scope{}), do: Presence.known_offers()

  def list_offers(%Scope{}, id), do: Presence.offers(id)

  def list_granted_workbench_provider_ids(%Scope{}, floor_id) do
    Repo.all(
      from grant in Matara.WorkbenchProviders.FloorGrant,
        where: grant.floor_id == ^floor_id,
        select: grant.workbench_provider_id
    )
  end

  defdelegate await(ref, timeout), to: Calls

  def create_workbench(%Scope{}, id, workbench_id, offer, %AccessToken{} = access_token),
    do: Calls.start(id, {:create_workbench, workbench_id, offer, access_token})

  def list_workbenches(%Scope{}, id), do: Calls.start(id, :list_workbenches)

  def destroy_workbench(%Scope{}, id, workbench_id),
    do: Calls.start(id, {:destroy_workbench, workbench_id})

  def exec_workbench(%Scope{}, id, workbench_id, %Command{} = command),
    do: Calls.start(id, {:exec_workbench, workbench_id, command})

  def write_file(%Scope{}, id, workbench_id, %FileWrite{} = file_write),
    do: Calls.start(id, {:write_file, workbench_id, file_write})

  def read_file(%Scope{}, id, workbench_id, %FileRead{} = file_read),
    do: Calls.start(id, {:read_file, workbench_id, file_read})

  def start_agent(%Scope{}, id, workbench_id, harness, inference \\ nil),
    do: Calls.start(id, {:start_agent, workbench_id, harness, inference})

  def stop_agent(%Scope{}, id, workbench_id), do: Calls.start(id, {:stop_agent, workbench_id})

  def attach_agent(%Scope{}, id, workbench_id, last_received),
    do: Calls.start(id, {:attach_agent, workbench_id, last_received})

  def send_messages_ack(%Scope{}, id, workbench_id, last_received),
    do: Calls.notify(id, {:messages_ack, workbench_id, last_received})

  def send_agent_message(%Scope{}, id, workbench_id, seq, message),
    do: Calls.notify(id, {:agent_message, workbench_id, seq, message})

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
         {:ok, deleted} <-
           Repo.transact(fn ->
             with {:ok, deleted} <- Repo.delete(workbench_provider),
                  {:ok, _job} <- TokenCleanup.enqueue(deleted.id) do
               {:ok, deleted}
             end
           end) do
      Phoenix.PubSub.broadcast(Matara.PubSub, topic(deleted.id), :workbench_provider_deleted)
      {:ok, deleted}
    end
  end

  def list_workbench_provider_tokens(scope, %WorkbenchProvider{} = workbench_provider) do
    with :ok <- Bodyguard.permit(__MODULE__, :manage_workbench_providers, scope),
         do:
           Enum.map(
             Tokens.list_for(scope, principal(workbench_provider)),
             &WorkbenchProviderToken.from_access_token/1
           )
  end

  def create_workbench_provider_token(scope, %WorkbenchProvider{} = workbench_provider, attrs) do
    with :ok <- Bodyguard.permit(__MODULE__, :manage_workbench_providers, scope),
         {:ok, %{name: name}} <- Input.parse_input(attrs, name: {:nonempty_string, 200}) do
      with {:ok, token} <-
             Access.create_token(%{principal: principal(workbench_provider), name: name}),
           do: {:ok, WorkbenchProviderToken.from_access_token(token)}
    end
  end

  def delete_workbench_provider_token(scope, %AccessToken{} = token) do
    with :ok <- Bodyguard.permit(__MODULE__, :manage_workbench_providers, scope),
         :ok <- Access.revoke_token(token) do
      Tokens.notify_revoked(token.id)
      {:ok, token}
    end
  end

  defp topic(id), do: "workbench-provider:#{id}"

  defp mark_connected(%WorkbenchProvider{} = provider),
    do: %{provider | connected: Connections.connected?(provider.id)}

  defp principal(%WorkbenchProvider{id: id}),
    do:
      WorkbenchProviderPrincipal.to_principal(%WorkbenchProviderPrincipal{
        workbench_provider_id: id
      })
end
