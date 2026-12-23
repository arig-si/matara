defmodule Matara.Extensions do
  @moduledoc "Installation Extension registration, and the connections Matara keeps with the registered Extensions."

  @behaviour Bodyguard.Policy

  import Ecto.Query

  alias Matara.Encryption
  alias Matara.Extensions.Connection
  alias Matara.Extensions.Extension
  alias Matara.Extensions.Hub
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
         {:ok, deleted} <- Repo.delete(extension) do
      registrations_changed()
      {:ok, deleted}
    end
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

  def healthy?(hub \\ Hub), do: Hub.healthy?(hub)

  def faults(hub \\ Hub), do: Hub.faults(hub)

  def connected(hub \\ Hub), do: Hub.connected(hub)

  def request(identifier, method, params, timeout, hub \\ Hub) do
    case Hub.connection(hub, identifier) do
      nil -> {:error, :not_connected}
      connection -> Connection.request(connection, method, params, timeout)
    end
  end

  defp registrations_changed,
    do: Phoenix.PubSub.broadcast(Matara.PubSub, @registrations_topic, :extension_registrations)

  defp faults_topic(hub), do: "extensions:faults:#{inspect(hub)}"

  defp decrypt_key(ciphertext) do
    case Encryption.decrypt(ciphertext, @salt) do
      {:ok, key} -> key
      :error -> nil
    end
  end
end
