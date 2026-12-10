defmodule Matara.Floors.Queries.Files do
  @moduledoc false
  import Ecto.Query

  alias Matara.Access.Scope
  alias Matara.Files
  alias Matara.Floors.FloorFile
  alias Matara.Repo

  def file_exists?(floor_id, sha256, visible \\ & &1) do
    Files.digest?(sha256) and Repo.exists?(floor_file(floor_id, sha256, visible))
  end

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

  def floor_file(floor_id, sha256, visible) do
    query = from file in FloorFile, as: :file, where: file.floor_id == ^floor_id
    from file in visible.(query), where: file.sha256 == ^sha256
  end

  def stream_file(file, acc, receive_chunk),
    do: Files.stream_file(Scope.system(), file, acc, receive_chunk)
end
