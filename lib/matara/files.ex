defmodule Matara.Files do
  @moduledoc """
  Storage of Files and their bytes.

  This context authorizes no person or runner and applies no visibility rules.
  Every function that reads or writes File rows or stored bytes accepts only
  `Matara.Accounts.Scope.system/0`; the owning contexts authorize their callers
  first and then call here.
  """

  import Ecto.Query

  alias Matara.Accounts.Scope
  alias Matara.Files.{File, Storage}
  alias Matara.Repo

  @digest ~r/\A[a-f0-9]{64}\z/

  @doc "Pattern of a SHA-256 digest as stored."
  def digest_format, do: @digest

  def digest?(sha256), do: is_binary(sha256) and Regex.match?(@digest, sha256)

  def validate_bundle_size!(path) do
    case Storage.check_size(path) do
      :ok ->
        :ok

      {:error, reason} ->
        raise Elixir.File.Error, action: "prepare File", path: path, reason: reason
    end
  end

  @doc "Queryable of all Files, for the caller to join or narrow by Floor and digest."
  def files_query(scope) do
    with :ok <- authorize(scope), do: {:ok, File}
  end

  @doc "The File of a Floor with the digest, once `visible` has narrowed the query."
  def get_file(scope, floor_id, sha256, visible \\ & &1) do
    with :ok <- authorize(scope),
         true <- digest?(sha256),
         %File{} = file <- Repo.one(from_floor(floor_id, sha256, visible)) do
      {:ok, download(file)}
    else
      {:error, _} = error -> error
      _ -> {:error, :not_found}
    end
  end

  @doc "Whether a File of the Floor with the digest exists, once `visible` has narrowed the query."
  def file_exists?(scope, floor_id, sha256, visible \\ & &1) do
    with :ok <- authorize(scope) do
      digest?(sha256) and Repo.exists?(from_floor(floor_id, sha256, visible))
    end
  end

  defp from_floor(floor_id, sha256, visible) do
    query = from file in File, as: :file, where: file.floor_id == ^floor_id
    from file in visible.(query), where: file.sha256 == ^sha256
  end

  @doc "Metadata of the Floor's Files with the digests, by digest."
  def file_metadata_by_digest(scope, floor_id, digests) do
    with :ok <- authorize(scope) do
      files =
        from(file in File, where: file.floor_id == ^floor_id and file.sha256 in ^digests)
        |> Repo.all()
        |> Map.new(&{&1.sha256, Map.take(&1, [:sha256, :size, :media_type])})

      {:ok, files}
    end
  end

  def floor_files(scope, floor_id) do
    with :ok <- authorize(scope) do
      {:ok,
       Repo.all(
         from file in File,
           where: file.floor_id == ^floor_id,
           order_by: file.id
       )}
    end
  end

  def remove_floor_files(scope, floor_id, files \\ []) do
    with :ok <- authorize(scope) do
      {backend, config} = Storage.backend()

      case backend.delete(floor_id, files, config) do
        :ok ->
          :ok

        {:error, reason} ->
          raise Elixir.File.Error, action: "delete Files", path: floor_id, reason: reason
      end
    end
  end

  def stream_file(scope, %{storage_key: key}, acc, receive_chunk) do
    with :ok <- authorize(scope) do
      {backend, config} = Storage.backend()
      backend.get(key, acc, receive_chunk, config)
    end
  end

  defp register_file(floor_id, metadata, content_type) do
    attrs =
      Map.merge(metadata, %{floor_id: floor_id, media_type: Storage.media_type(content_type)})

    Repo.insert_all(File, [attrs],
      on_conflict: :nothing,
      conflict_target: [:floor_id, :sha256]
    )

    Repo.get_by!(File, floor_id: floor_id, sha256: metadata.sha256)
  end

  @doc "Public metadata of a stored File."
  def metadata(file), do: Map.take(file, [:id, :sha256, :media_type, :size])

  @doc "Download metadata of a stored File."
  def download(file) do
    Map.put(metadata(file), :storage_key, {file.floor_id, file.sha256})
  end

  @doc "Path of an uploaded file, or an upload error."
  def upload_path(%Plug.Upload{path: path}) when is_binary(path), do: {:ok, path}
  def upload_path(_upload), do: Storage.upload_error("is required")

  @doc "Checks the upload against the size limit."
  def validate_upload_size(path) do
    case Storage.check_size(path) do
      :ok -> :ok
      {:error, :efbig} -> Storage.size_error()
    end
  end

  def with_uploads(scope, floor_id, uploads, record) do
    with :ok <- authorize(scope), do: store_uploads(floor_id, uploads, record)
  end

  defp store_uploads(_floor_id, [], record), do: record.({[], fn _ -> :ok end})

  defp store_uploads(floor_id, uploads, record) do
    {backend, config} = Storage.backend()
    backend.with_uploads(floor_id, uploads, config, record)
  end

  # Record Files only as part of the caller's authorized transaction.
  def register_uploads(scope, floor_id, {uploads, publish}) do
    with :ok <- authorize(scope) do
      Storage.map_uploads(uploads, fn upload ->
        with :ok <- publish.(upload) do
          file = register_file(floor_id, upload.metadata, upload[:content_type])
          {:ok, {upload, file}}
        end
      end)
    end
  end

  @doc "Stores one upload and records it with `record`."
  def with_upload(scope, floor_id, path, content_type, record) do
    case with_uploads(scope, floor_id, [%{path: path, content_type: content_type}], record) do
      {:error, {:upload, _, %Elixir.File.Error{reason: :efbig}}} -> Storage.size_error()
      {:error, {:upload, _, error}} -> raise error
      result -> result
    end
  end

  defp authorize(%Scope{kind: :system}), do: :ok
  defp authorize(_scope), do: {:error, :forbidden}
end
