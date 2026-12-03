defmodule Matara.Files.Storage do
  @moduledoc false

  alias Matara.Files.Storage.Disk

  @type key :: {floor_id :: String.t(), sha256 :: String.t()}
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
  @callback with_uploads(String.t(), [upload()], config(), (batch() -> result)) ::
              result | upload_error()
            when result: term()
  @callback get(key(), acc, (binary(), acc -> {:cont, acc} | {:halt, acc}), config()) ::
              {:ok, acc} | {:error, reason()}
            when acc: term()
  # Remove a deleted Floor's bytes. Safe to repeat: the job that calls it is retried.
  @callback delete(floor_id :: String.t(), digests :: [String.t()], config()) ::
              :ok | {:error, reason()}

  def backend, do: Application.get_env(:matara, :file_storage, {Disk, []})

  @max_file_size 104_857_600
  @default_media_type "application/octet-stream"

  def check_size(path) do
    if File.stat!(path).size > @max_file_size, do: {:error, :efbig}, else: :ok
  end

  def size_error, do: upload_error("must be at most #{@max_file_size} bytes")
  def upload_error(message), do: {:error, Ecto.Changeset.add_error(change(), :file, message)}

  def map_uploads(uploads, operation) do
    uploads
    |> Enum.reduce_while({:ok, []}, fn upload, {:ok, completed} ->
      try do
        case operation.(upload) do
          {:ok, value} -> {:cont, {:ok, [value | completed]}}
          {:error, reason} -> upload_failure(upload, reason)
        end
      rescue
        error in File.Error -> upload_failure(upload, error.reason)
      end
    end)
    |> case do
      {:ok, completed} -> {:ok, Enum.reverse(completed)}
      error -> error
    end
  end

  defp upload_failure(upload, reason) do
    error = %File.Error{action: "publish File", path: upload.path, reason: reason}
    {:halt, {:error, {:upload, upload, error}}}
  end

  def measure(%{path: source} = upload, write_chunk \\ fn _chunk -> :ok end) do
    result =
      source
      |> File.stream!(65_536)
      |> Enum.reduce_while({:crypto.hash_init(:sha256), 0}, fn chunk, {hash, size} ->
        size = size + byte_size(chunk)

        if size > @max_file_size do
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

  def media_type(type) when is_binary(type) do
    with true <- Regex.match?(~r/\A[\x20-\x7E]+\z/, type),
         {:ok, _, _, _} <- Plug.Conn.Utils.content_type(type) do
      type
    else
      _ -> @default_media_type
    end
  end

  def media_type(_type), do: @default_media_type
  defp change, do: Ecto.Changeset.change({%{}, %{file: :string}})
  def root, do: Path.expand(System.get_env("MATARA_FILES_DIR", "matara-data"))
end
