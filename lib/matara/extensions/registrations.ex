defmodule Matara.Extensions.Registrations do
  @moduledoc false

  import Ecto.Query

  alias Matara.Encryption
  alias Matara.Extensions.Extension
  alias Matara.Extensions.Policy
  alias Matara.Extensions.Timers
  alias Matara.Page
  alias Matara.Repo

  @salt "extension-key:v1"
  @metadata [:identifier, :title, :handle, :websocket_url, :enabled, :registered_at]
  @private_query [log: false, telemetry_event: nil]
  @registrations_topic "extensions:registrations"

  def encrypted_keys, do: Repo.all(from e in Extension, select: {e, @salt})

  def replace_key_ciphertext(%Extension{} = extension, ciphertext) do
    query =
      from e in Extension,
        where: e.identifier == ^extension.identifier and e.ciphertext == ^extension.ciphertext

    {replaced, _} = Repo.update_all(query, [set: [ciphertext: ciphertext]], @private_query)
    replaced
  end

  def list(scope, page) do
    with :ok <- Bodyguard.permit(Policy, :list, scope) do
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
    with :ok <- Bodyguard.permit(Policy, :register, scope) do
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
                handle: fragment("COALESCE(?, EXCLUDED.handle)", extension.handle),
                websocket_url: fragment("EXCLUDED.websocket_url"),
                enabled: fragment("EXCLUDED.enabled"),
                ciphertext: fragment("EXCLUDED.ciphertext"),
                registered_at: fragment("EXCLUDED.registered_at")
              ]
            ]
          ),
        returning: [:handle]
      ]

      with {:ok, saved} <- Repo.insert(changeset, options ++ @private_query) do
        registrations_changed()
        {:ok, saved |> Map.take(@metadata) |> Map.put(:key, key)}
      end
    end
  end

  def get_extension!(scope, identifier),
    do: Extension |> Extension.readable_by(scope) |> Repo.get!(identifier)

  def route_target(identifier) do
    with {:ok, extension} <- fetch_enabled(identifier),
         key when is_function(key) <- decrypt_key(extension.ciphertext) do
      {:ok, %{websocket_url: extension.websocket_url, key: key}}
    else
      nil -> {:error, :not_connected}
      error -> error
    end
  end

  defp fetch_enabled(identifier) do
    with true <- Extension.identifier?(identifier),
         %Extension{enabled: true} = extension <-
           Repo.get(Extension, identifier, @private_query) do
      {:ok, extension}
    else
      _none -> {:error, :not_found}
    end
  end

  def set_enabled(scope, %Extension{} = extension, attrs) do
    with :ok <- Bodyguard.permit(Policy, :set_enabled, scope, extension),
         {:ok, updated} <-
           extension |> Extension.enabled_changeset(attrs) |> Repo.update(@private_query) do
      registrations_changed()
      {:ok, updated}
    end
  end

  def delete_extension(scope, %Extension{} = extension) do
    with :ok <- Bodyguard.permit(Policy, :delete_extension, scope, extension),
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

  def with_handles([]), do: []

  def with_handles(identifiers) do
    Repo.all(
      from extension in Extension,
        where: extension.identifier in ^identifiers and not is_nil(extension.handle),
        order_by: extension.identifier,
        select: map(extension, [:identifier, :handle])
    )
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

  defp registrations_changed,
    do: Phoenix.PubSub.broadcast(Matara.PubSub, @registrations_topic, :extension_registrations)

  defp decrypt_key(ciphertext) do
    case Encryption.decrypt(ciphertext, @salt) do
      {:ok, key} -> fn -> key end
      :error -> nil
    end
  end
end
