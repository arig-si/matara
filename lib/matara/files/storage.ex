defmodule Matara.Files.Storage do
  @moduledoc false

  alias Matara.Files.Storage.Disk
  alias Matara.Files.Upload

  @type sha256 :: String.t()
  @type metadata :: %{sha256: String.t(), size: non_neg_integer()}
  @type config :: keyword()
  @type reason :: File.posix() | :not_found

  @type upload :: %{required(:path) => Path.t(), optional(atom()) => term()}
  @type prepared :: %{
          required(:path) => Path.t(),
          required(:metadata) => metadata(),
          optional(atom()) => term()
        }
  @type batch :: {[prepared()], (prepared() -> :ok | {:error, reason()})}
  @type upload_error :: {:error, {:upload, upload(), File.Error.t()}}

  # Prepare bytes before registration, then supply a batch and publisher for the transaction.
  @callback with_uploads([upload()], config(), (batch() -> result)) ::
              result | upload_error()
            when result: term()
  @callback get(sha256(), acc, (binary(), acc -> {:cont, acc} | {:halt, acc}), config()) ::
              {:ok, acc} | {:error, reason()}
            when acc: term()
  @callback delete(sha256(), config()) :: :ok | {:error, reason()}

  def backend, do: Application.get_env(:matara, :file_storage, {Disk, []})

  def check_size(path) do
    if File.stat!(path).size > Upload.max_size(), do: {:error, :efbig}, else: :ok
  end

  def measure(%{path: source} = upload, write_chunk \\ fn _chunk -> :ok end) do
    result =
      source
      |> File.stream!(65_536)
      |> Enum.reduce_while({:crypto.hash_init(:sha256), 0}, fn chunk, {hash, size} ->
        size = size + byte_size(chunk)

        if size > Upload.max_size() do
          {:halt, {:error, :efbig}}
        else
          :ok = write_chunk.(chunk)
          {:cont, {:crypto.hash_update(hash, chunk), size}}
        end
      end)

    case result do
      {:error, :efbig} = error ->
        error

      {hash, size} ->
        sha256 = hash |> :crypto.hash_final() |> Base.encode16(case: :lower)
        {:ok, Map.put(upload, :metadata, %{sha256: sha256, size: size})}
    end
  end
end
