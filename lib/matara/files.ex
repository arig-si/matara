defmodule Matara.Files do
  @moduledoc "Floor-local Files."

  import Ecto.Query

  alias Matara.{Accounts, Floors, Repo}
  alias Matara.Accounts.Scope
  alias Matara.Files.{File, Storage}
  alias Matara.Floors.{Floor, Revision}
  alias Matara.History.Event
  alias Matara.Work.{Access, Order, Page}

  @digest ~r/\A[a-f0-9]{64}\z/

  def put_file(scope, floor_id, upload) do
    with :ok <- Floors.authorize_file(scope, floor_id, :write),
         {:ok, path} <- upload_path(upload) do
      with_upload(floor_id, path, upload.content_type, fn batch ->
        lock_floor(floor_id, fn ->
          with :ok <- Floors.authorize_file(scope, floor_id, :write),
               {:ok, [{_, file}]} <- register_uploads(floor_id, batch) do
            {:ok, file_metadata(file)}
          end
        end)
      end)
    end
  end

  def validate_bundle_size!(path) do
    case Storage.check_size(path) do
      :ok ->
        :ok

      {:error, reason} ->
        raise Elixir.File.Error, action: "prepare File", path: path, reason: reason
    end
  end

  def list_files(scope, floor_id, page) do
    with {:ok, query} <- file_read_query(scope, floor_id) do
      Page.list(query, :sha256, page, &file_metadata/1, @digest)
    end
  end

  def get_file(scope, floor_id, sha256) do
    with {:ok, query} <- file_read_query(scope, floor_id),
         true <- digest?(sha256),
         %File{} = file <- Repo.one(from file in query, where: file.sha256 == ^sha256) do
      {:ok, download(file)}
    else
      {:error, _} = error -> error
      _ -> {:error, :not_found}
    end
  end

  defp file_read_query(scope, floor_id) do
    with :ok <- Floors.authorize_file(scope, floor_id, :read),
         {:ok, scope} <- Accounts.refresh_scope(scope) do
      query = from file in File, as: :file, where: file.floor_id == ^floor_id
      {:ok, visible_files(query, scope)}
    end
  end

  defp visible_files(query, %Scope{kind: :person, role: role}) when role in [:owner, :admin],
    do: query

  defp visible_files(query, %Scope{kind: :runner} = scope) do
    archives =
      from skill in Floors.assigned_skill_archives(scope),
        where:
          skill.floor_id == parent_as(:file).floor_id and
            skill.file_sha256 == parent_as(:file).sha256,
        select: 1

    where(query, exists(subquery(attachments(scope))) or exists(subquery(archives)))
  end

  defp visible_files(query, %Scope{kind: :person} = scope) do
    where(query, exists(subquery(attachments(scope))))
  end

  defp attachments(scope) do
    # Read the attempt's attachments from History after the current return is cleared.
    returned =
      from event in Event,
        where:
          event.order_id == parent_as(:item).order_id and event.item_id == parent_as(:item).id and
            event.kind == "returned",
        where:
          fragment(
            "? -> 'attachments' @> jsonb_build_array(jsonb_build_object('file', jsonb_build_object('sha256', ?)))",
            event.detail,
            parent_as(:file).sha256
          ),
        select: 1

    from item in Access.items(scope),
      as: :item,
      join: order in Order,
      on: item.order_id == order.id,
      join: revision in Revision,
      on: order.revision_id == revision.id,
      where: revision.floor_id == parent_as(:file).floor_id,
      where:
        fragment(
          "to_jsonb(? || ?) @> jsonb_build_array(jsonb_build_object('file_sha256', ?))",
          item.attachments,
          item.returned_attachments,
          parent_as(:file).sha256
        ) or exists(subquery(returned)),
      select: 1
  end

  def digest?(sha256), do: is_binary(sha256) and Regex.match?(@digest, sha256)

  def file_attachable?(%Scope{kind: :runner} = scope, floor_id, sha256) do
    with true <- digest?(sha256),
         {:ok, query} <- file_read_query(scope, floor_id) do
      Repo.exists?(from file in query, where: file.sha256 == ^sha256)
    else
      _ -> false
    end
  end

  def file_attachable?(_scope, floor_id, sha256) do
    digest?(sha256) and
      Repo.exists?(
        from file in File,
          where: file.floor_id == ^floor_id and file.sha256 == ^sha256
      )
  end

  @doc "Query of all Files, for joining by Floor and digest."
  def files_query, do: File

  def floor_files(floor_id) do
    Repo.all(
      from file in File,
        where: file.floor_id == ^floor_id,
        order_by: file.id
    )
  end

  def remove_floor_files(floor_id, files \\ []) do
    {backend, config} = Storage.backend()

    case backend.delete(floor_id, files, config) do
      :ok ->
        :ok

      {:error, reason} ->
        raise Elixir.File.Error, action: "delete Files", path: floor_id, reason: reason
    end
  end

  def stream_file(%{storage_key: key}, acc, receive_chunk) do
    {backend, config} = Storage.backend()
    backend.get(key, acc, receive_chunk, config)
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

  # Serialize generic File publication with Floor deletion and disk cleanup.
  defp lock_floor(floor_id, fun) do
    Repo.transact(fn ->
      case Repo.one(
             from floor in Floor,
               where: floor.id == ^floor_id,
               select: floor.id,
               lock: "FOR KEY SHARE"
           ) do
        nil -> {:error, :not_found}
        _floor -> fun.()
      end
    end)
  end

  defp file_metadata(file), do: Map.take(file, [:id, :sha256, :media_type, :size])

  @doc "Download metadata of a stored File."
  def download(file) do
    Map.put(file_metadata(file), :storage_key, {file.floor_id, file.sha256})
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

  def with_uploads(_floor_id, [], record), do: record.({[], fn _ -> :ok end})

  def with_uploads(floor_id, uploads, record) do
    {backend, config} = Storage.backend()
    backend.with_uploads(floor_id, uploads, config, record)
  end

  # Record Files only as part of the caller's authorized transaction.
  def register_uploads(floor_id, {uploads, publish}) do
    Storage.map_uploads(uploads, fn upload ->
      with :ok <- publish.(upload) do
        file = register_file(floor_id, upload.metadata, upload[:content_type])
        {:ok, {upload, file}}
      end
    end)
  end

  @doc "Stores one upload and records it with `record`."
  def with_upload(floor_id, path, content_type, record) do
    case with_uploads(floor_id, [%{path: path, content_type: content_type}], record) do
      {:error, {:upload, _, %Elixir.File.Error{reason: :efbig}}} -> Storage.size_error()
      {:error, {:upload, _, error}} -> raise error
      result -> result
    end
  end
end
