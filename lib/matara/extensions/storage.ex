defmodule Matara.Extensions.Storage do
  @moduledoc "The keys and values Matara keeps for each Extension. Values are encrypted."

  @behaviour Matara.Extensions.RequestHandler

  import Ecto.Changeset, only: [add_error: 4, apply_action: 2, change: 2]
  import Ecto.Query

  alias Matara.Encryption
  alias Matara.Extensions.Redacted
  alias Matara.Extensions.StorageEntry
  alias Matara.Input
  alias Matara.Repo

  require Logger

  @salt "extension-storage:v1"
  @private_query [log: false, telemetry_event: nil]
  @max_keys 1_000

  @methods ~w(storage/set storage/get storage/delete storage/list)

  def handlers, do: Map.new(@methods, &{&1, __MODULE__})

  @impl true
  def handle_request(identifier, method, params) do
    case handle(identifier, method, Redacted.reveal(params)) do
      {:ok, result} -> {:ok, Redacted.wrap(result)}
      {:error, %Ecto.Changeset{} = changeset} -> invalid_params(changeset)
      :error -> invalid_params()
    end
  rescue
    error -> failed(identifier, method, inspect(error.__struct__))
  catch
    kind, _reason -> failed(identifier, method, inspect(kind))
  end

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

  defp handle(identifier, "storage/set", %{} = params) do
    changeset = StorageEntry.changeset(%StorageEntry{extension_identifier: identifier}, params)

    with {:ok, %{key: key, value: json}} <- apply_action(changeset, :insert),
         :ok <- check_room(changeset, identifier, key),
         {:ok, _entry} <- upsert(changeset, Encryption.encrypt(json, @salt)) do
      {:ok, %{}}
    end
  end

  defp handle(identifier, "storage/get", %{} = params) do
    with {:ok, key} <- fetch_key(params) do
      case Repo.one(entry(identifier, key), @private_query) do
        nil -> {:ok, nil}
        entry -> read(entry)
      end
    end
  end

  defp handle(identifier, "storage/delete", %{} = params) do
    with {:ok, key} <- fetch_key(params) do
      Repo.delete_all(entry(identifier, key), @private_query)
      {:ok, %{}}
    end
  end

  defp handle(identifier, "storage/list", %{"prefix" => prefix}) when is_binary(prefix) do
    query =
      from entry in StorageEntry,
        where: entry.extension_identifier == ^identifier,
        order_by: entry.key,
        select: %{key: entry.key, secret: entry.secret}

    entries =
      query
      |> Repo.all(@private_query)
      |> Enum.filter(&String.starts_with?(&1.key, prefix))

    {:ok, %{entries: entries}}
  end

  defp handle(_identifier, _method, _params), do: :error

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
    |> change(ciphertext: ciphertext, updated_at: DateTime.utc_now())
    |> Repo.insert(options ++ @private_query)
  end

  defp entry(identifier, key),
    do: from(e in StorageEntry, where: e.extension_identifier == ^identifier and e.key == ^key)

  defp read(entry) do
    {:ok, value} = decrypt(entry)
    {:ok, %{value: value, secret: entry.secret}}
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

  defp failed(identifier, method, what) do
    Logger.error("#{method} of Extension #{identifier} failed: #{what}")
    {:error, -32_603, "Internal error"}
  end

  defp invalid_params, do: {:error, -32_602, "Invalid params"}

  defp invalid_params(changeset),
    do: {:error, -32_602, "Invalid params", %{errors: Input.traverse_errors(changeset)}}
end
