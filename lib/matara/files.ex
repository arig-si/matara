defmodule Matara.Files do
  @moduledoc """
  Storage of Files and their bytes.

  A File row is one stored object, held by exactly one owner row in another
  context. Several rows may share a digest; the bytes are stored once per digest
  and removed when the last row with that digest is deleted.
  """

  @behaviour Bodyguard.Policy

  import Ecto.Query

  alias Elixir.File.Error
  alias Matara.Files.File
  alias Matara.Files.Release
  alias Matara.Files.Storage
  alias Matara.Files.Upload
  alias Matara.Repo

  @registration_timeout to_timeout(minute: 3)

  defdelegate authorize(action, scope, params), to: Matara.Files.Policy

  defdelegate digest_format(), to: File
  defdelegate digest?(sha256), to: File

  def validate_bundle_size!(path) do
    case Storage.check_size(path) do
      :ok ->
        :ok

      {:error, reason} ->
        raise Error, action: "prepare File", path: path, reason: reason
    end
  end

  @doc "Path of an uploaded file, or an upload error."
  def upload_path(%Plug.Upload{path: path}) when is_binary(path), do: {:ok, path}
  def upload_path(_upload), do: Upload.upload_error("is required")

  @doc "Checks the upload against the size limit."
  def validate_upload_size(path) do
    case Storage.check_size(path) do
      :ok -> :ok
      {:error, :efbig} -> Upload.size_error()
    end
  end

  @doc "Metadata of the File with the id, for `stream_file/4`."
  def fetch_file(scope, id) do
    with {:ok, files} <- get_files(scope, [id]) do
      case Map.fetch(files, id) do
        {:ok, file} -> {:ok, file}
        :error -> {:error, :not_found}
      end
    end
  end

  @doc "Metadata of the Files with the ids, by id. Unknown ids are left out."
  def get_files(scope, ids) do
    with :ok <- Bodyguard.permit(__MODULE__, :get_files, scope) do
      files =
        from(file in File, where: file.id in ^Enum.uniq(ids))
        |> Repo.all()
        |> Map.new(&{&1.id, metadata(&1)})

      {:ok, files}
    end
  end

  @doc "Streams the bytes of a File that `fetch_file/2` or `get_files/2` returned."
  def stream_file(scope, %{sha256: sha256}, acc, receive_chunk) do
    with :ok <- Bodyguard.permit(__MODULE__, :stream_file, scope) do
      {backend, config} = Storage.backend()
      backend.get(sha256, acc, receive_chunk, config)
    end
  end

  @doc """
  New File rows with the bytes of the Files with the ids, by source id.

  Returns `{:error, :not_found}` when any source row is missing.
  """
  def copy_files(scope, ids) do
    with :ok <- Bodyguard.permit(__MODULE__, :copy_files, scope) do
      ids = Enum.uniq(ids)

      Repo.transact(fn ->
        sources = Repo.all(from file in File, where: file.id in ^ids, lock: "FOR SHARE")

        if length(sources) == length(ids) do
          {:ok,
           Map.new(sources, fn source ->
             copy = %File{} |> Map.merge(Map.take(source, fields())) |> Repo.insert!()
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

  Takes File IDs and digests, or digests alone for unowned bytes. Keep both
  for retries, even if the File rows
  are already gone. A File an owner row still holds is refused with
  `{:error, :held}`. Call it after the owner's transaction commits.
  """
  def delete_files(scope, files) do
    with :ok <- Bodyguard.permit(__MODULE__, :delete_files, scope),
         :ok <- delete_rows(for %{id: id} <- files, do: id) do
      files
      |> Enum.map(& &1.sha256)
      |> Enum.uniq()
      |> Enum.each(&remove_unused/1)
    end
  end

  defp delete_rows([]), do: :ok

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
        raise Error, action: "delete File", path: sha256, reason: reason
    end
  end

  def with_uploads(scope, uploads, record) do
    with :ok <- Bodyguard.permit(__MODULE__, :with_uploads, scope),
         do: store_uploads(uploads, record)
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
    with :ok <- Bodyguard.permit(__MODULE__, :register_uploads, scope) do
      Repo.transact(fn ->
        Upload.map_uploads(uploads, fn upload ->
          sha256 = upload.metadata.sha256
          Repo.query!("SELECT pg_advisory_xact_lock_shared(hashtextextended($1, 0))", [sha256])

          with :ok <- publish.(upload) do
            attrs =
              Map.put(upload.metadata, :media_type, Upload.media_type(upload[:content_type]))

            file = Repo.insert!(struct(File, Map.take(attrs, fields())))
            {:ok, {upload, metadata(file)}}
          end
        end)
      end)
    end
  end

  @doc "Stores one upload and records it with `record`."
  def with_upload(scope, path, content_type, record) do
    scope
    |> with_uploads([%{path: path, content_type: content_type}], record)
    |> single_upload_result()
  end

  @doc "Runs deferred publication and owner registration in a new transaction."
  def with_deferred_upload(scope, path, record) do
    if Repo.in_transaction?(),
      do: raise(ArgumentError, "deferred upload requires a new transaction")

    with :ok <- Bodyguard.permit(__MODULE__, :with_uploads, scope) do
      {backend, config} = Storage.backend()

      [%{path: path}]
      |> backend.with_uploads([{:defer_publish, true} | config], fn batch ->
        register_deferred(batch, record)
      end)
      |> single_upload_result()
    end
  end

  defp register_deferred({uploads, publish}, record) do
    publication = make_ref()

    track_publish = fn upload ->
      with :ok <- publish.(upload) do
        Process.put(publication, upload.metadata.sha256)
        :ok
      end
    end

    try do
      case Repo.transact(fn -> record.({uploads, track_publish}) end,
             timeout: @registration_timeout
           ) do
        {:ok, _} = registered ->
          Process.delete(publication)
          registered

        error ->
          error
      end
    after
      if digest = Process.delete(publication) do
        Oban.insert!(Release.new(%{files: [%{sha256: digest}]}))
      end
    end
  end

  defp single_upload_result({:error, {:upload, _, %Error{reason: :efbig}}}),
    do: Upload.size_error()

  defp single_upload_result({:error, {:upload, _, error}}), do: raise(error)
  defp single_upload_result(result), do: result

  defp fields, do: [:sha256, :size, :media_type]
  defp metadata(file), do: Map.take(file, [:id, :sha256, :media_type, :size])
end
