defmodule Matara.Extensions.Connections do
  @moduledoc false

  alias Matara.Extensions.Announcement
  alias Matara.Extensions.Health
  alias Matara.Extensions.Registrations

  def public_route?(identifier, path, connection_manager) do
    connection_manager
    |> connected()
    |> Enum.any?(&(&1.identifier == identifier and Announcement.public_route?(&1, path)))
  end

  def subscribe_to_faults(connection_manager),
    do: Phoenix.PubSub.subscribe(Matara.PubSub, faults_topic(connection_manager))

  def publish_faults(connection_manager, faults),
    do:
      Phoenix.PubSub.broadcast(
        Matara.PubSub,
        faults_topic(connection_manager),
        {:extension_faults, faults}
      )

  def subscribe_to_statuses(connection_manager),
    do: Phoenix.PubSub.subscribe(Matara.PubSub, statuses_topic(connection_manager))

  def publish_statuses(connection_manager, statuses),
    do:
      Phoenix.PubSub.broadcast(
        Matara.PubSub,
        statuses_topic(connection_manager),
        {:extension_statuses, statuses}
      )

  @doc "Each enabled Extension's connection: `:connecting`, `:down` or `{:up, announcement}`."
  def statuses(connection_manager), do: read_health(connection_manager, :statuses, %{})

  def healthy?(connection_manager), do: faults(connection_manager) == []

  def faults(connection_manager), do: read_health(connection_manager, :faults, [Health.unread()])

  @doc """
  The Extensions that are connected and have answered `initialize`, dependencies first.

  It does not say whether Extensions are healthy: when they are not, the list leaves out
  those that are not connected, keeps those that have a fault, and cannot honor a
  dependency that is missing or cyclic. A caller of an Extension Hook checks `healthy?/1`.
  """
  def connected(connection_manager), do: read_health(connection_manager, :connected, [])

  @doc "The connected Extensions with a handle that offer media models."
  def media_model_extensions(connection_manager) do
    Registrations.with_handles(
      for %{identifier: id, media_models: true} <- connected(connection_manager), do: id
    )
  end

  @doc "The identifiers of the connected Extensions that offer web providers."
  def web_provider_extensions(connection_manager) do
    for %{identifier: identifier, web_providers: true} <- connected(connection_manager),
        do: identifier
  end

  def decision_provider_extensions(connection_manager) do
    for %{identifier: identifier, decision_providers: true} <- connected(connection_manager),
        do: identifier
  end

  def tool_extensions(connection_manager) do
    Registrations.with_handles(
      for %{identifier: id, tools: true} <- connected(connection_manager), do: id
    )
  end

  @doc "The connected Extensions, dependencies first, read at one moment at which they are healthy."
  def healthy_connected(connection_manager) do
    case read_health(connection_manager, :healthy_connected, :unhealthy) do
      :unhealthy -> :unhealthy
      connected -> {:ok, connected}
    end
  end

  def connection(connection_manager, identifier) do
    case read_health(connection_manager, :connections, %{}) do
      %{^identifier => connection} -> {:ok, connection}
      _not_connected -> {:error, :not_connected}
    end
  end

  defp read_health(connection_manager, key, without_table) do
    case :ets.whereis(connection_manager) do
      :undefined -> without_table
      table -> :ets.lookup_element(table, key, 2)
    end
  end

  defp faults_topic(connection_manager), do: "extensions:faults:#{inspect(connection_manager)}"

  defp statuses_topic(connection_manager),
    do: "extensions:statuses:#{inspect(connection_manager)}"
end
