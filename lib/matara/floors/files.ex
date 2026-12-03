defmodule Matara.Floors.Files do
  @moduledoc "A Floor's Files: upload, listing, download, and removal with the Floor."

  import Ecto.Query

  alias Matara.{Accounts, Files, Floors, Repo, Work}
  alias Matara.Accounts.Scope
  alias Matara.Floors.{Floor, Skills}
  alias Matara.Work.Page

  def put_file(scope, floor_id, upload) do
    with :ok <- Floors.authorize_file(scope, floor_id, :write),
         {:ok, path} <- Files.upload_path(upload) do
      Files.with_upload(Scope.system(), floor_id, path, upload.content_type, fn batch ->
        lock_floor(floor_id, fn ->
          with :ok <- Floors.authorize_file(scope, floor_id, :write),
               {:ok, [{_, file}]} <- Files.register_uploads(Scope.system(), floor_id, batch) do
            {:ok, Files.metadata(file)}
          end
        end)
      end)
    end
  end

  def list_files(scope, floor_id, page) do
    with {:ok, visible} <- read_filter(scope, floor_id),
         {:ok, files} <- Files.files_query(Scope.system()) do
      query =
        from file in visible.(from(file in files, as: :file)), where: file.floor_id == ^floor_id

      Page.list(query, :sha256, page, &Files.metadata/1, Files.digest_format())
    end
  end

  def get_file(scope, floor_id, sha256) do
    with {:ok, visible} <- read_filter(scope, floor_id) do
      Files.get_file(Scope.system(), floor_id, sha256, visible)
    end
  end

  @doc "Whether the scope can read a File of the Floor with the digest."
  def file_readable?(scope, floor_id, sha256) do
    case read_filter(scope, floor_id) do
      {:ok, visible} -> Files.file_exists?(Scope.system(), floor_id, sha256, visible) == true
      _ -> false
    end
  end

  @doc "Streams a File that `get_file/3`, or a Skill download, returned."
  def stream_file(file, acc, receive_chunk),
    do: Files.stream_file(Scope.system(), file, acc, receive_chunk)

  @doc "The Floor's Files, to remove after the Floor is deleted."
  def collect(floor_id) do
    {:ok, files} = Files.floor_files(Scope.system(), floor_id)
    files
  end

  def remove(floor_id, files), do: Files.remove_floor_files(Scope.system(), floor_id, files)

  defp read_filter(scope, floor_id) do
    with :ok <- Floors.authorize_file(scope, floor_id, :read),
         {:ok, scope} <- Accounts.refresh_scope(scope) do
      {:ok, &visible_files(&1, scope)}
    end
  end

  defp visible_files(query, %Scope{kind: :person, role: role}) when role in [:owner, :admin],
    do: query

  defp visible_files(query, %Scope{kind: :runner} = scope) do
    archives =
      from skill in Skills.assigned_skills(scope),
        where:
          skill.floor_id == parent_as(:file).floor_id and
            skill.file_sha256 == parent_as(:file).sha256,
        select: 1

    where(query, exists(subquery(Work.attached_files(scope))) or exists(subquery(archives)))
  end

  defp visible_files(query, %Scope{kind: :person} = scope) do
    where(query, exists(subquery(Work.attached_files(scope))))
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
end
