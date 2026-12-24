defmodule Matara.Extensions do
  @moduledoc "Installation Extension registration, and the connections Matara keeps with the registered Extensions."

  @behaviour Bodyguard.Policy

  import Ecto.Query

  alias Matara.Encryption
  alias Matara.Extensions.Connection
  alias Matara.Extensions.Extension
  alias Matara.Extensions.Health
  alias Matara.Extensions.Hub
  alias Matara.Extensions.Supervisor, as: ExtensionsSupervisor
  alias Matara.Extensions.Timers
  alias Matara.Page
  alias Matara.Repo

  defdelegate authorize(action, scope, params), to: Matara.Extensions.Policy

  @salt "extension-key:v1"
  @metadata [:identifier, :websocket_url, :registered_at]
  @private_query [log: false, telemetry_event: nil]
  @registrations_topic "extensions:registrations"

  defdelegate identifier?(value), to: Extension

  def encrypted_keys, do: Repo.all(from e in Extension, select: {e, @salt})

  def replace_key_ciphertext(%Extension{} = extension, ciphertext) do
    extension |> Ecto.Changeset.change(ciphertext: ciphertext) |> Repo.update!()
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
        on_conflict: {:replace, [:websocket_url, :ciphertext, :registered_at]}
      ]

      with {:ok, saved} <- Repo.insert(changeset, options ++ @private_query) do
        registrations_changed()
        {:ok, saved |> Map.take(@metadata) |> Map.put(:key, key)}
      end
    end
  end

  def get_extension!(scope, identifier),
    do: Extension |> Extension.readable_by(scope) |> Repo.get!(identifier)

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
          {extension.identifier, extension.websocket_url, extension.ciphertext,
           extension.registered_at}

    for {identifier, url, ciphertext, registered_at} <- Repo.all(query, @private_query) do
      %{
        identifier: identifier,
        websocket_url: url,
        key: decrypt_key(ciphertext),
        registered_at: registered_at
      }
    end
  end

  def subscribe_to_registrations,
    do: Phoenix.PubSub.subscribe(Matara.PubSub, @registrations_topic)

  def subscribe_to_faults(hub \\ Hub),
    do: Phoenix.PubSub.subscribe(Matara.PubSub, faults_topic(hub))

  def publish_faults(hub, faults),
    do: Phoenix.PubSub.broadcast(Matara.PubSub, faults_topic(hub), {:extension_faults, faults})

  def healthy?(hub \\ Hub), do: faults(hub) == []

  def faults(hub \\ Hub), do: read_health(hub, :faults, [Health.unread()])

  @doc """
  The Extensions that are connected and have answered `initialize`, dependencies first.

  It does not say whether Extensions are healthy: when they are not, the list leaves out
  those that are not connected, keeps those that have a fault, and cannot honor a
  dependency that is missing or cyclic. A caller of an Extension Hook checks `healthy?/1`.
  """
  def connected(hub \\ Hub), do: read_health(hub, :connected, [])

  @doc "The connected Extensions, dependencies first, read at one moment at which they are healthy."
  def healthy_connected(hub \\ Hub) do
    case read_health(hub, :healthy_connected, :unhealthy) do
      :unhealthy -> :unhealthy
      connected -> {:ok, connected}
    end
  end

  @doc "Those of the identifiers that an Extension is registered under."
  def registered(identifiers) do
    Repo.all(
      from extension in Extension,
        where: extension.identifier in ^identifiers,
        select: extension.identifier
    )
  end

  defdelegate unavailable?(faults, identifier), to: Health

  def request(identifier, method, params, timeout, hub \\ Hub) do
    with {:ok, connection} <- connection(hub, identifier),
         do: Connection.request(connection, method, params, timeout)
  end

  def request_in_background(identifier, method, params, timeout, answered, hub \\ Hub) do
    with {:ok, connection} <- connection(hub, identifier),
         {:ok, _task} <-
           Task.Supervisor.start_child(ExtensionsSupervisor.tasks(hub), fn ->
             answered.(Connection.request(connection, method, params, timeout))
           end),
         do: :ok
  end

  def notify(identifier, method, params, hub \\ Hub) do
    with {:ok, connection} <- connection(hub, identifier),
         do: Connection.notify(connection, method, params)
  end

  defp connection(hub, identifier) do
    case read_health(hub, :connections, %{}) do
      %{^identifier => connection} -> {:ok, connection}
      _not_connected -> {:error, :not_connected}
    end
  end

  defp read_health(hub, key, without_table) do
    case :ets.whereis(hub) do
      :undefined -> without_table
      table -> :ets.lookup_element(table, key, 2)
    end
  end

  defp registrations_changed,
    do: Phoenix.PubSub.broadcast(Matara.PubSub, @registrations_topic, :extension_registrations)

  defp faults_topic(hub), do: "extensions:faults:#{inspect(hub)}"

  defp decrypt_key(ciphertext) do
    case Encryption.decrypt(ciphertext, @salt) do
      {:ok, key} -> fn -> key end
      :error -> nil
    end
  end
end
