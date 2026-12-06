defmodule Matara.Floors.UseCases.Files do
  import Ecto.Query
  import Matara.Access.Scope, only: [is_admin: 1, is_member: 1, system: 0]

  alias Matara.{Files, Repo}
  alias Matara.Access.Scope
  alias Matara.Floors.{FloorFile, Queries}
  alias Matara.Page

  def put_file(scope, floor_id, upload) do
    with :ok <- authorize_file(scope, floor_id, :write_file),
         {:ok, path} <- Files.upload_path(upload) do
      Files.with_upload(system(), path, upload.content_type, fn batch ->
        lock_floor(floor_id, fn ->
          with :ok <- authorize_file(scope, floor_id, :write_file),
               {:ok, [{_, file}]} <- record_files(floor_id, batch) do
            {:ok, file}
          end
        end)
      end)
    end
  end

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
        Files.get_file(system(), file_id)

      nil ->
        with {:ok, [{_, file}]} <- Files.register_uploads(system(), {[upload], publish}) do
          Repo.insert!(%FloorFile{floor_id: floor_id, file_id: file.id, sha256: file.sha256})
          {:ok, file}
        end
    end
  end

  def list_files(scope, floor_id, page, attached_files) do
    with {:ok, visible} <- read_filter(scope, floor_id, attached_files),
         {:ok, page} <-
           Page.paginate(
             from(file in visible.(from(file in FloorFile, as: :file)),
               where: file.floor_id == ^floor_id
             ),
             :sha256,
             page,
             & &1,
             Files.digest_format()
           ),
         {:ok, files} <- Files.get_files(system(), Enum.map(page.data, & &1.file_id)) do
      {:ok, %{page | data: Enum.map(page.data, &Map.fetch!(files, &1.file_id))}}
    end
  end

  def get_file(scope, floor_id, sha256, attached_files) do
    with {:ok, visible} <- read_filter(scope, floor_id, attached_files),
         true <- Files.digest?(sha256),
         %FloorFile{file_id: file_id} <-
           Repo.one(Queries.Files.floor_file(floor_id, sha256, visible)) do
      Files.get_file(system(), file_id)
    else
      {:error, _} = error -> error
      _ -> {:error, :not_found}
    end
  end

  def file_readable?(scope, floor_id, sha256, attached_files) do
    case read_filter(scope, floor_id, attached_files) do
      {:ok, visible} -> Queries.Files.file_exists?(floor_id, sha256, visible)
      _ -> false
    end
  end

  def delete_floor_files(floor_id) do
    {_count, file_ids} =
      Repo.delete_all(
        from file in FloorFile, where: file.floor_id == ^floor_id, select: file.file_id
      )

    file_ids
  end

  def delete_files(file_ids) do
    {:ok, files} = Files.get_files(system(), file_ids)
    Files.delete_files(system(), Map.values(files))
  end

  defp read_filter(scope, floor_id, attached_files) do
    with :ok <- authorize_file(scope, floor_id, :read_file),
         do: {:ok, &visible_files(&1, scope, attached_files)}
  end

  defp visible_files(query, scope, _attached_files) when is_admin(scope), do: query

  defp visible_files(query, %Scope{kind: kind}, attached_files) when kind in [:person, :runner] do
    where(query, exists(subquery(attached_files)))
  end

  defp lock_floor(floor_id, fun) do
    Repo.transact(fn ->
      case Queries.Floors.lock_floor(floor_id, :key_share) do
        {:ok, _floor} -> fun.()
        {:error, :not_found} = error -> error
      end
    end)
  end

  defp authorize_file(scope, floor_id, action) do
    with {:ok, _floor} <- Queries.Floors.fetch_floor(floor_id), do: authorize(scope, action)
  end

  defp authorize(%Scope{kind: :system}, :write_file), do: :ok
  defp authorize(%Scope{kind: :person}, :read_file), do: :ok
  defp authorize(%Scope{kind: :runner}, :read_file), do: :ok
  defp authorize(scope, :write_file) when is_member(scope), do: :ok
  defp authorize(_scope, _action), do: {:error, :forbidden}
end
