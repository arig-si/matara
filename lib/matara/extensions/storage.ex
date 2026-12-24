defmodule Matara.Extensions.Storage do
  @moduledoc "The keys and values Matara keeps for each Extension. Values are encrypted."

  @behaviour Matara.Extensions.RequestHandler

  import Ecto.Query

  alias Matara.Encryption
  alias Matara.Extensions.Extension
  alias Matara.Extensions.Redacted
  alias Matara.Extensions.StorageEntry
  alias Matara.Ids
  alias Matara.Repo

  require Logger

  @salt "extension-storage:v1"
  @private_query [log: false, telemetry_event: nil]

  @max_key_bytes 256
  @max_value_bytes 65_536
  @max_keys 1_000

  @methods ~w(storage/set storage/get storage/delete storage/list)
  @invalid_params -32_602
  @internal_error {:error, -32_603, "Internal error"}

  def handlers, do: Map.new(@methods, &{&1, __MODULE__})

  @impl true
  def handle_request(identifier, method, params) do
    with {:ok, result} <- handle(identifier, method, Redacted.reveal(params)),
         do: {:ok, Redacted.wrap(result)}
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

  defp handle(identifier, "storage/set", %{"key" => key, "value" => value} = params) do
    secret = Map.get(params, "secret", false)

    with :ok <- check_key(key),
         true <- is_boolean(secret) || invalid_params(),
         {:ok, encoded} <- encode(value) do
      put(identifier, key, secret, Encryption.encrypt(encoded, @salt))
    end
  end

  defp handle(identifier, "storage/get", %{"key" => key}) do
    with :ok <- check_key(key) do
      case Repo.one(entry(identifier, key), @private_query) do
        nil -> {:ok, nil}
        entry -> read(entry)
      end
    end
  end

  defp handle(identifier, "storage/delete", %{"key" => key}) do
    with :ok <- check_key(key) do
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

  defp handle(_identifier, _method, _params), do: invalid_params()

  defp put(identifier, key, secret, ciphertext) do
    stored = from entry in StorageEntry, where: entry.extension_identifier == ^identifier
    existing = from entry in stored, where: entry.key == ^key
    count = from entry in stored, select: count()

    id = TypeID.uuid(Ids.new_extension_storage_entry_id())

    source =
      from extension in Extension,
        where: extension.identifier == ^identifier,
        where: exists(existing) or subquery(count) < @max_keys,
        select: %{
          id: type(^id, Ecto.UUID),
          extension_identifier: extension.identifier,
          key: type(^key, :string),
          secret: type(^secret, :boolean),
          ciphertext: type(^ciphertext, :binary),
          updated_at: type(^DateTime.utc_now(), :utc_datetime_usec)
        }

    options = [
      conflict_target: [:extension_identifier, :key],
      on_conflict: {:replace, [:secret, :ciphertext, :updated_at]}
    ]

    case Repo.insert_all(StorageEntry, source, options ++ @private_query) do
      {1, _} -> {:ok, %{}}
      {0, _} -> not_stored(identifier)
    end
  end

  defp not_stored(identifier) do
    registered = from extension in Extension, where: extension.identifier == ^identifier

    if Repo.exists?(registered, @private_query),
      do: invalid_params("an Extension stores at most #{@max_keys} keys"),
      else: @internal_error
  end

  defp entry(identifier, key),
    do: from(e in StorageEntry, where: e.extension_identifier == ^identifier and e.key == ^key)

  defp read(entry) do
    case decrypt(entry) do
      {:ok, value} -> {:ok, %{value: value, secret: entry.secret}}
      :error -> @internal_error
    end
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

  defp check_key(key) when is_binary(key) do
    cond do
      byte_size(key) not in 1..@max_key_bytes or not String.valid?(key) ->
        invalid_params("a key is 1 to #{@max_key_bytes} bytes of UTF-8")

      String.contains?(key, <<0>>) ->
        invalid_params("a key holds no U+0000")

      true ->
        :ok
    end
  end

  defp check_key(_key), do: invalid_params()

  defp encode(value) do
    encoded = JSON.encode!(value)

    if byte_size(encoded) <= @max_value_bytes,
      do: {:ok, encoded},
      else: invalid_params("a value is at most #{@max_value_bytes} bytes as JSON")
  end

  defp failed(identifier, method, what) do
    Logger.error("#{method} of Extension #{identifier} failed: #{what}")
    @internal_error
  end

  defp invalid_params, do: {:error, @invalid_params, "Invalid params"}
  defp invalid_params(limit), do: {:error, @invalid_params, "Invalid params: " <> limit}
end
