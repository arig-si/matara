defmodule Matara.Files do
  @moduledoc """
  Storage of Files and their bytes.

  A File row is one stored object, held by exactly one owner row in another
  context. Several rows may share a digest; the bytes are stored once per digest
  and removed when the last row with that digest is deleted.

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

  @doc "Metadata of the File with the id, for `stream_file/4`."
  def get_file(scope, id) do
    with {:ok, files} <- get_files(scope, [id]) do
      case Map.fetch(files, id) do
        {:ok, file} -> {:ok, file}
        :error -> {:error, :not_found}
      end
    end
  end

  @doc "Metadata of the Files with the ids, by id. Unknown ids are left out."
  def get_files(scope, ids) do
    with :ok <- authorize(scope) do
      files =
        from(file in File, where: file.id in ^Enum.uniq(ids))
        |> Repo.all()
        |> Map.new(&{&1.id, metadata(&1)})

      {:ok, files}
    end
  end

  @doc "Streams the bytes of a File that `get_file/2` or `get_files/2` returned."
  def stream_file(scope, %{sha256: sha256}, acc, receive_chunk) do
    with :ok <- authorize(scope) do
      {backend, config} = Storage.backend()
      backend.get(sha256, acc, receive_chunk, config)
    end
  end

  @doc """
  New File rows with the bytes of the Files with the ids, by source id.

  Returns `{:error, :not_found}` when any source row is missing.
  """
  def copy_files(scope, ids) do
    with :ok <- authorize(scope) do
      ids = Enum.uniq(ids)

      Repo.transact(fn ->
        sources = Repo.all(from file in File, where: file.id in ^ids, lock: "FOR SHARE")

        if length(sources) == length(ids) do
          {:ok,
           Map.new(sources, fn source ->
             copy = Repo.insert!(%File{} |> Map.merge(Map.take(source, fields())))
             {source.id, copy.id}
           end)}
        else
          {:error, :not_found}
        end
      end)
    end
  end

  @doc """
  Deletes the Files and removes the bytes of each digest no remaining row uses.

  Takes Files as `get_files/2` returned them. The owner deletes its rows first:
  a File an owner row still holds is refused with `{:error, :held}`. Call it
  after the owner's transaction commits.
  """
  def delete_files(scope, files) do
    with :ok <- authorize(scope),
         :ok <- delete_rows(Enum.map(files, & &1.id)) do
      files
      |> Enum.map(& &1.sha256)
      |> Enum.uniq()
      |> Enum.each(&remove_unused/1)
    end
  end

  defp delete_rows(ids) do
    Repo.transact(fn ->
      Repo.delete_all(from file in File, where: file.id in ^ids)
      {:ok, :deleted}
    end)

    :ok
  rescue
    error in Postgrex.Error ->
      if error.postgres[:code] == :foreign_key_violation,
        do: {:error, :held},
        else: reraise(error, __STACKTRACE__)
  end

  defp remove_unused(sha256) do
    {backend, config} = Storage.backend()

    result =
      Repo.transact(fn ->
        Repo.query!("SELECT pg_advisory_xact_lock(hashtextextended($1, 0))", [sha256])

        if Repo.exists?(from file in File, where: file.sha256 == ^sha256) do
          {:ok, :kept}
        else
          with :ok <- backend.delete(sha256, config), do: {:ok, :removed}
        end
      end)

    case result do
      {:ok, _} ->
        :ok

      {:error, reason} ->
        raise Elixir.File.Error, action: "delete File", path: sha256, reason: reason
    end
  end

  def with_uploads(scope, uploads, record) do
    with :ok <- authorize(scope), do: store_uploads(uploads, record)
  end

  defp store_uploads([], record), do: record.({[], fn _ -> :ok end})

  defp store_uploads(uploads, record) do
    {backend, config} = Storage.backend()
    backend.with_uploads(uploads, config, record)
  end

  @doc """
  Publishes prepared uploads and records a new File row for each.

  Record Files only as part of the caller's authorized transaction.
  """
  def register_uploads(scope, {uploads, publish}) do
    with :ok <- authorize(scope) do
      Repo.transact(fn ->
        Storage.map_uploads(uploads, fn upload ->
          sha256 = upload.metadata.sha256
          Repo.query!("SELECT pg_advisory_xact_lock_shared(hashtextextended($1, 0))", [sha256])

          with :ok <- publish.(upload) do
            attrs =
              Map.put(upload.metadata, :media_type, Storage.media_type(upload[:content_type]))

            file = Repo.insert!(struct(File, Map.take(attrs, fields())))
            {:ok, {upload, metadata(file)}}
          end
        end)
      end)
    end
  end

  @doc "Stores one upload and records it with `record`."
  def with_upload(scope, path, content_type, record) do
    case with_uploads(scope, [%{path: path, content_type: content_type}], record) do
      {:error, {:upload, _, %Elixir.File.Error{reason: :efbig}}} -> Storage.size_error()
      {:error, {:upload, _, error}} -> raise error
      result -> result
    end
  end

  defp fields, do: [:sha256, :size, :media_type]
  defp metadata(file), do: Map.take(file, [:id, :sha256, :media_type, :size])

  defp authorize(%Scope{kind: :system}), do: :ok
  defp authorize(_scope), do: {:error, :forbidden}
end
