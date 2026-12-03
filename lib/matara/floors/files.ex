defmodule Matara.Floors.Files do
  @moduledoc """
  A Floor's Files: upload, listing, download, and removal with the Floor.

  Each Floor File holds one File, and a Floor has one Floor File per digest.
  """

  import Ecto.Query

  alias Matara.{Accounts, Files, Floors, Repo, Work}
  alias Matara.Accounts.Scope
  alias Matara.Floors.{Floor, FloorFile}
  alias Matara.Work.Page

  def put_file(scope, floor_id, upload) do
    with :ok <- Floors.authorize_file(scope, floor_id, :write),
         {:ok, path} <- Files.upload_path(upload) do
      Files.with_upload(Scope.system(), path, upload.content_type, fn batch ->
        lock_floor(floor_id, fn ->
          with :ok <- Floors.authorize_file(scope, floor_id, :write),
               {:ok, [{_, file}]} <- record_files(floor_id, batch) do
            {:ok, file}
          end
        end)
      end)
    end
  end

  @doc """
  Records prepared uploads as Floor Files, inside the caller's transaction.

  Bytes the Floor already holds return its existing File.
  """
  def record_files(floor_id, {uploads, publish}) do
    uploads
    |> Enum.reduce_while({:ok, []}, fn upload, {:ok, recorded} ->
      case record_file(floor_id, upload, publish) do
        {:ok, file} -> {:cont, {:ok, [{upload, file} | recorded]}}
        {:error, _} = error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, recorded} -> {:ok, Enum.reverse(recorded)}
      error -> error
    end
  end

  defp record_file(floor_id, upload, publish) do
    sha256 = upload.metadata.sha256

    Repo.query!("SELECT pg_advisory_xact_lock(hashtextextended($1, 0))", [
      "floor_file:#{floor_id}:#{sha256}"
    ])

    case Repo.get_by(FloorFile, floor_id: floor_id, sha256: sha256) do
      %FloorFile{file_id: file_id} ->
        Files.get_file(Scope.system(), file_id)

      nil ->
        with {:ok, [{_, file}]} <- Files.register_uploads(Scope.system(), {[upload], publish}) do
          Repo.insert!(%FloorFile{floor_id: floor_id, file_id: file.id, sha256: file.sha256})
          {:ok, file}
        end
    end
  end

  def list_files(scope, floor_id, page) do
    with {:ok, visible} <- read_filter(scope, floor_id),
         {:ok, page} <-
           Page.list(
             from(file in visible.(from(file in FloorFile, as: :file)),
               where: file.floor_id == ^floor_id
             ),
             :sha256,
             page,
             & &1,
             Files.digest_format()
           ),
         {:ok, files} <- Files.get_files(Scope.system(), Enum.map(page.data, & &1.file_id)) do
      {:ok, %{page | data: Enum.map(page.data, &Map.fetch!(files, &1.file_id))}}
    end
  end

  def get_file(scope, floor_id, sha256) do
    with {:ok, visible} <- read_filter(scope, floor_id),
         true <- Files.digest?(sha256),
         %FloorFile{file_id: file_id} <- Repo.one(floor_file(floor_id, sha256, visible)) do
      Files.get_file(Scope.system(), file_id)
    else
      {:error, _} = error -> error
      _ -> {:error, :not_found}
    end
  end

  @doc "Whether the scope can read a File of the Floor with the digest."
  def file_readable?(scope, floor_id, sha256) do
    case read_filter(scope, floor_id) do
      {:ok, visible} -> file_exists?(floor_id, sha256, visible)
      _ -> false
    end
  end

  @doc "Whether the Floor has a File with the digest, for a caller that has authorized access."
  def file_exists?(floor_id, sha256, visible \\ & &1) do
    Files.digest?(sha256) and Repo.exists?(floor_file(floor_id, sha256, visible))
  end

  @doc "Metadata of the Floor's Files with the digests, by digest."
  def file_metadata_by_digest(floor_id, digests) do
    floor_files =
      Repo.all(
        from file in FloorFile, where: file.floor_id == ^floor_id and file.sha256 in ^digests
      )

    {:ok, files} = Files.get_files(Scope.system(), Enum.map(floor_files, & &1.file_id))

    Map.new(floor_files, fn %{sha256: sha256, file_id: id} ->
      {sha256, Map.take(Map.fetch!(files, id), [:sha256, :size, :media_type])}
    end)
  end

  defp floor_file(floor_id, sha256, visible) do
    query = from file in FloorFile, as: :file, where: file.floor_id == ^floor_id
    from file in visible.(query), where: file.sha256 == ^sha256
  end

  @doc "Streams a File that `get_file/3`, or a Skill download, returned."
  def stream_file(file, acc, receive_chunk),
    do: Files.stream_file(Scope.system(), file, acc, receive_chunk)

  @doc "Deletes the Floor's Floor Files and returns their File ids, for `delete_files/1`."
  def delete_floor_files(floor_id) do
    {_count, file_ids} =
      Repo.delete_all(
        from file in FloorFile, where: file.floor_id == ^floor_id, select: file.file_id
      )

    file_ids
  end

  def floor_files?(floor_id),
    do: Repo.exists?(from file in FloorFile, where: file.floor_id == ^floor_id)

  @doc "Deletes Files whose owner rows are gone, with bytes no other File uses."
  def delete_files(file_ids) do
    {:ok, files} = Files.get_files(Scope.system(), file_ids)
    Files.delete_files(Scope.system(), Map.values(files))
  end

  defp read_filter(scope, floor_id) do
    with :ok <- Floors.authorize_file(scope, floor_id, :read),
         {:ok, scope} <- Accounts.refresh_scope(scope) do
      {:ok, &visible_files(&1, scope)}
    end
  end

  defp visible_files(query, %Scope{kind: :person, role: role}) when role in [:owner, :admin],
    do: query

  defp visible_files(query, %Scope{kind: kind} = scope) when kind in [:person, :runner] do
    where(query, exists(subquery(Work.attached_files(scope))))
  end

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
end
