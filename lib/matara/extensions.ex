defmodule Matara.Extensions do
  @moduledoc "Installation Extension registration, and the connections Matara keeps with the registered Extensions."

  @behaviour Bodyguard.Policy

  import Ecto.Query

  alias Matara.Encryption
  alias Matara.Extensions.Announcement
  alias Matara.Extensions.Connection
  alias Matara.Extensions.ConnectionManager
  alias Matara.Extensions.Extension
  alias Matara.Extensions.Health
  alias Matara.Extensions.Storage
  alias Matara.Extensions.Timers
  alias Matara.Page
  alias Matara.Repo

  defdelegate authorize(action, scope, params), to: Matara.Extensions.Policy

  @salt "extension-key:v1"
  @metadata [:identifier, :title, :short_name, :websocket_url, :enabled, :registered_at]
  @private_query [log: false, telemetry_event: nil]
  @registrations_topic "extensions:registrations"

  defdelegate identifier?(value), to: Extension

  defdelegate parse_ui_fragment(fragment, identifier),
    to: Matara.Extensions.UiFragment,
    as: :parse

  def encrypted_keys, do: Repo.all(from e in Extension, select: {e, @salt})

  def replace_key_ciphertext(%Extension{} = extension, ciphertext) do
    query =
      from e in Extension,
        where: e.identifier == ^extension.identifier and e.ciphertext == ^extension.ciphertext

    {replaced, _} = Repo.update_all(query, [set: [ciphertext: ciphertext]], @private_query)
    replaced
  end

  defdelegate encrypted_storage_values, to: Storage, as: :encrypted_values
  defdelegate replace_storage_ciphertext(entry, ciphertext), to: Storage, as: :replace_ciphertext

  def list_storage(scope, identifier) do
    with :ok <- Bodyguard.permit(__MODULE__, :list_storage, scope) do
      extension = get_extension!(scope, identifier)
      {:ok, Storage.entries(extension.identifier)}
    end
  end

  def list(scope, page) do
    with :ok <- Bodyguard.permit(__MODULE__, :list, scope) do
      Page.paginate(
        from(extension in Extension, select: map(extension, ^@metadata)),
        :identifier,
        page,
        &Function.identity/1,
        Extension.identifier_regex()
      )
    end
  end

  @doc "What every user may know of the registered Extensions."
  def list_titles(_scope) do
    Repo.all(
      from extension in Extension,
        order_by: [extension.title, extension.identifier],
        select: map(extension, [:identifier, :title, :enabled])
    )
  end

  def register(scope, identifier, attrs) do
    with :ok <- Bodyguard.permit(__MODULE__, :register, scope) do
      key = 32 |> :crypto.strong_rand_bytes() |> Base.url_encode64(padding: false)

      changeset =
        %Extension{}
        |> Extension.changeset(Map.put(attrs, "identifier", identifier))
        |> Ecto.Changeset.change(
          ciphertext: Encryption.encrypt(key, @salt),
          registered_at: DateTime.utc_now(:microsecond)
        )

      options = [
        conflict_target: :identifier,
        on_conflict:
          from(extension in Extension,
            update: [
              set: [
                title: fragment("EXCLUDED.title"),
                short_name: fragment("COALESCE(?, EXCLUDED.short_name)", extension.short_name),
                websocket_url: fragment("EXCLUDED.websocket_url"),
                enabled: fragment("EXCLUDED.enabled"),
                ciphertext: fragment("EXCLUDED.ciphertext"),
                registered_at: fragment("EXCLUDED.registered_at")
              ]
            ]
          ),
        returning: [:short_name]
      ]

      with {:ok, saved} <- Repo.insert(changeset, options ++ @private_query) do
        registrations_changed()
        {:ok, saved |> Map.take(@metadata) |> Map.put(:key, key)}
      end
    end
  end

  def get_extension!(scope, identifier),
    do: Extension |> Extension.readable_by(scope) |> Repo.get!(identifier)

  def public_route?(identifier, path, connection_manager \\ ConnectionManager) do
    connection_manager
    |> connected()
    |> Enum.any?(&(&1.identifier == identifier and Announcement.public_route?(&1, path)))
  end

  def route_target(scope, identifier, connection_manager \\ ConnectionManager) do
    with :ok <- Bodyguard.permit(__MODULE__, :use_routes, scope),
         {:ok, extension} <- fetch_enabled(identifier),
         {:ok, _connection} <- connection(connection_manager, identifier),
         key when is_function(key) <- decrypt_key(extension.ciphertext) do
      {:ok, %{websocket_url: extension.websocket_url, key: key}}
    else
      nil -> {:error, :not_connected}
      error -> error
    end
  end

  defp fetch_enabled(identifier) do
    with true <- identifier?(identifier),
         %Extension{enabled: true} = extension <-
           Repo.get(Extension, identifier, @private_query) do
      {:ok, extension}
    else
      _none -> {:error, :not_found}
    end
  end

  def set_enabled(scope, %Extension{} = extension, attrs) do
    with :ok <- Bodyguard.permit(__MODULE__, :set_enabled, scope, extension),
         {:ok, updated} <-
           extension |> Extension.enabled_changeset(attrs) |> Repo.update(@private_query) do
      registrations_changed()
      {:ok, updated}
    end
  end

  def delete_extension(scope, %Extension{} = extension) do
    with :ok <- Bodyguard.permit(__MODULE__, :delete_extension, scope, extension),
         {:ok, deleted} <- delete_with_timers(extension) do
      registrations_changed()
      {:ok, deleted}
    end
  end

  defp delete_with_timers(extension) do
    Repo.transact(fn ->
      with {:ok, deleted} <- Repo.delete(extension) do
        Timers.cancel_all(deleted.identifier)
        {:ok, deleted}
      end
    end)
  end

  def connection_targets do
    query =
      from extension in Extension,
        select:
          {extension.identifier, extension.websocket_url, extension.enabled, extension.ciphertext,
           extension.registered_at}

    for {identifier, url, enabled, ciphertext, registered_at} <- Repo.all(query, @private_query) do
      %{
        identifier: identifier,
        websocket_url: url,
        enabled: enabled,
        key: decrypt_key(ciphertext),
        registered_at: registered_at
      }
    end
  end

  def subscribe_to_registrations,
    do: Phoenix.PubSub.subscribe(Matara.PubSub, @registrations_topic)

  def subscribe_to_faults(connection_manager \\ ConnectionManager),
    do: Phoenix.PubSub.subscribe(Matara.PubSub, faults_topic(connection_manager))

  def publish_faults(connection_manager, faults),
    do:
      Phoenix.PubSub.broadcast(
        Matara.PubSub,
        faults_topic(connection_manager),
        {:extension_faults, faults}
      )

  def subscribe_to_statuses(connection_manager \\ ConnectionManager),
    do: Phoenix.PubSub.subscribe(Matara.PubSub, statuses_topic(connection_manager))

  def publish_statuses(connection_manager, statuses),
    do:
      Phoenix.PubSub.broadcast(
        Matara.PubSub,
        statuses_topic(connection_manager),
        {:extension_statuses, statuses}
      )

  @doc "Each enabled Extension's connection: `:connecting`, `:down` or `{:up, announcement}`."
  def statuses(connection_manager \\ ConnectionManager),
    do: read_health(connection_manager, :statuses, %{})

  def healthy?(connection_manager \\ ConnectionManager), do: faults(connection_manager) == []

  def faults(connection_manager \\ ConnectionManager),
    do: read_health(connection_manager, :faults, [Health.unread()])

  @doc """
  The Extensions that are connected and have answered `initialize`, dependencies first.

  It does not say whether Extensions are healthy: when they are not, the list leaves out
  those that are not connected, keeps those that have a fault, and cannot honor a
  dependency that is missing or cyclic. A caller of an Extension Hook checks `healthy?/1`.
  """
  def connected(connection_manager \\ ConnectionManager),
    do: read_health(connection_manager, :connected, [])

  @doc "The identifiers of the connected Extensions that offer media models."
  def media_model_extensions(connection_manager \\ ConnectionManager) do
    for %{identifier: identifier, media_models: true} <- connected(connection_manager),
        do: identifier
  end

  @doc "The identifiers of the connected Extensions that offer web providers."
  def web_provider_extensions(connection_manager \\ ConnectionManager) do
    for %{identifier: identifier, web_providers: true} <- connected(connection_manager),
        do: identifier
  end

  def decision_provider_extensions(connection_manager \\ ConnectionManager) do
    for %{identifier: identifier, decision_providers: true} <- connected(connection_manager),
        do: identifier
  end

  def tool_extensions(connection_manager \\ ConnectionManager) do
    case for(%{identifier: id, tools: true} <- connected(connection_manager), do: id) do
      [] ->
        []

      identifiers ->
        Repo.all(
          from extension in Extension,
            where: extension.identifier in ^identifiers and not is_nil(extension.short_name),
            order_by: extension.identifier,
            select: map(extension, [:identifier, :short_name])
        )
    end
  end

  @doc "The connected Extensions, dependencies first, read at one moment at which they are healthy."
  def healthy_connected(connection_manager \\ ConnectionManager) do
    case read_health(connection_manager, :healthy_connected, :unhealthy) do
      :unhealthy -> :unhealthy
      connected -> {:ok, connected}
    end
  end

  @doc "Whether each registered Extension among the identifiers is enabled."
  def enabled_by_identifier(identifiers) do
    Map.new(
      Repo.all(
        from extension in Extension,
          where: extension.identifier in ^identifiers,
          select: {extension.identifier, extension.enabled}
      )
    )
  end

  defdelegate unavailable?(faults, identifier), to: Health

  def request(identifier, method, params, timeout, connection_manager \\ ConnectionManager) do
    with {:ok, connection} <- connection(connection_manager, identifier),
         do: Connection.request(connection, method, params, timeout)
  end

  def notify(identifier, method, params, connection_manager \\ ConnectionManager) do
    with {:ok, connection} <- connection(connection_manager, identifier),
         do: Connection.notify(connection, method, params)
  end

  defp connection(connection_manager, identifier) do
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

  defp registrations_changed,
    do: Phoenix.PubSub.broadcast(Matara.PubSub, @registrations_topic, :extension_registrations)

  defp faults_topic(connection_manager), do: "extensions:faults:#{inspect(connection_manager)}"

  defp statuses_topic(connection_manager),
    do: "extensions:statuses:#{inspect(connection_manager)}"

  defp decrypt_key(ciphertext) do
    case Encryption.decrypt(ciphertext, @salt) do
      {:ok, key} -> fn -> key end
      :error -> nil
    end
  end
end
