defmodule Matara.Extensions.Storage do
  @moduledoc "The keys and values Matara keeps for each Extension. Values are encrypted."

  import Ecto.Changeset, only: [add_error: 3, add_error: 4, apply_action: 2, change: 2]
  import Ecto.Query

  alias Matara.Encryption
  alias Matara.Extensions.StorageEntry
  alias Matara.Repo

  @salt "extension-storage:v1"
  @private_query [log: false, telemetry_event: nil]
  @max_keys 1_000

  def entries(identifier) do
    query =
      from entry in StorageEntry,
        where: entry.extension_identifier == ^identifier,
        order_by: entry.key

    query |> Repo.all(@private_query) |> Enum.map(&shown/1)
  end

  def encrypted_values, do: Repo.all(from(e in StorageEntry, select: {e, @salt}), @private_query)

  def replace_ciphertext(%StorageEntry{} = read, ciphertext) do
    query =
      from e in StorageEntry, where: e.id == ^read.id and e.ciphertext == ^read.ciphertext

    {replaced, _} = Repo.update_all(query, [set: [ciphertext: ciphertext]], @private_query)
    replaced
  end

  def set(identifier, params) do
    changeset = StorageEntry.changeset(%StorageEntry{extension_identifier: identifier}, params)

    with {:ok, %{key: key, value: json}} <- apply_action(changeset, :insert),
         :ok <- check_room(changeset, identifier, key),
         {:ok, _entry} <- upsert(changeset, Encryption.encrypt(json, @salt)) do
      :ok
    end
  end

  def get(identifier, params) do
    with {:ok, key} <- fetch_key(params) do
      case Repo.one(entry(identifier, key), @private_query) do
        nil -> :not_found
        entry -> read(entry)
      end
    end
  end

  def delete(identifier, params) do
    with {:ok, key} <- fetch_key(params) do
      Repo.delete_all(entry(identifier, key), @private_query)
      :ok
    end
  end

  def list(identifier, prefix) when is_binary(prefix) do
    query =
      from entry in StorageEntry,
        where: entry.extension_identifier == ^identifier,
        order_by: entry.key,
        select: %{key: entry.key, secret: entry.secret}

    entries = Repo.all(query, @private_query)
    {:ok, Enum.filter(entries, &String.starts_with?(&1.key, prefix))}
  end

  def list(_identifier, _prefix),
    do: {:error, add_error(change(%StorageEntry{}, %{}), :prefix, "is invalid")}

  defp fetch_key(params) do
    changeset = StorageEntry.key_changeset(%StorageEntry{}, params)
    with {:ok, %{key: key}} <- apply_action(changeset, :validate), do: {:ok, key}
  end

  defp check_room(changeset, identifier, key) do
    stored = from entry in StorageEntry, where: entry.extension_identifier == ^identifier

    if Repo.exists?(entry(identifier, key), @private_query) or
         Repo.aggregate(stored, :count, @private_query) < @max_keys do
      :ok
    else
      message = "is one too many: an Extension stores at most %{count} keys"
      {:error, add_error(changeset, :key, message, count: @max_keys)}
    end
  end

  defp upsert(changeset, ciphertext) do
    options = [
      conflict_target: [:extension_identifier, :key],
      on_conflict: {:replace, [:secret, :ciphertext, :updated_at]}
    ]

    changeset
    |> change(ciphertext: ciphertext)
    |> Repo.insert(options ++ @private_query)
  end

  defp entry(identifier, key),
    do: from(e in StorageEntry, where: e.extension_identifier == ^identifier and e.key == ^key)

  defp read(entry) do
    {:ok, value} = decrypt(entry)
    {:ok, value, entry.secret}
  end

  defp shown(%StorageEntry{} = entry) do
    metadata = Map.take(entry, [:key, :secret, :updated_at])

    with false <- entry.secret,
         {:ok, value} <- decrypt(entry) do
      Map.put(metadata, :value, value)
    else
      _hidden_or_unreadable -> metadata
    end
  end

  defp decrypt(entry) do
    with {:ok, encoded} <- Encryption.decrypt(entry.ciphertext, @salt),
         do: {:ok, JSON.decode!(encoded)}
  end
end
