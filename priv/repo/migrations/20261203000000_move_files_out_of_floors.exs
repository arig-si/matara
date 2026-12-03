defmodule Matara.Repo.Migrations.MoveFilesOutOfFloors do
  use Ecto.Migration

  @uuid ~r/\A[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\z/
  @digest ~r/\A[a-f0-9]{64}\z/

  def up do
    create table(:floor_files) do
      add :floor_id, references(:floors, on_delete: :delete_all), null: false
      add :file_id, references(:files), null: false
      add :sha256, :text, null: false
    end

    create unique_index(:floor_files, [:file_id])
    create unique_index(:floor_files, [:floor_id, :sha256])

    # Every File so far belonged to its Floor; it keeps its id as a Floor File.
    execute """
    INSERT INTO floor_files (id, floor_id, file_id, sha256)
    SELECT id, floor_id, id, sha256 FROM files
    """

    alter table(:skills) do
      add :file_id, references(:files)
    end

    drop constraint(:skills, "skills_file_sha256_fkey")
    drop index(:files, [:floor_id, :sha256])

    # Each Skill gets its own File of the same bytes.
    execute """
    WITH archives AS MATERIALIZED (
      SELECT skill.id AS skill_id, uuidv7() AS file_id, file.sha256, file.media_type, file.size
      FROM skills skill
      JOIN files file ON file.floor_id = skill.floor_id AND file.sha256 = skill.file_sha256
    ),
    inserted AS (
      INSERT INTO files (id, floor_id, sha256, media_type, size)
      SELECT archive.file_id, skill.floor_id, archive.sha256, archive.media_type, archive.size
      FROM archives archive
      JOIN skills skill ON skill.id = archive.skill_id
    )
    UPDATE skills SET file_id = archive.file_id
    FROM archives archive
    WHERE skills.id = archive.skill_id
    """

    drop constraint(:skills, "skills_revision_id_fkey")

    alter table(:skills) do
      modify :file_id, :binary_id, null: false
      modify :revision_id, references(:revisions, on_delete: :delete_all), null: false
      remove :file_sha256
      remove :floor_id
    end

    create unique_index(:skills, [:file_id])

    alter table(:files) do
      remove :floor_id
    end

    # A File goes with the row that holds it, through any cascade.
    execute """
    CREATE FUNCTION delete_held_file() RETURNS trigger LANGUAGE plpgsql AS $$
    BEGIN
      DELETE FROM files WHERE id = OLD.file_id;
      RETURN NULL;
    END
    $$
    """

    for table <- ~w(floor_files skills) do
      execute """
      CREATE TRIGGER #{table}_delete_file AFTER DELETE ON #{table}
      FOR EACH ROW EXECUTE FUNCTION delete_held_file()
      """
    end

    flush()
    move_disk_bytes()
  end

  def down do
    raise Ecto.MigrationError,
      message: "Files cannot be moved back into Floors; restore a backup taken before the upgrade"
  end

  @doc """
  Moves Disk bytes from `<root>/<floor_id>/<sha256>` to `<root>/files/<sha256>`.

  Each step can be repeated: a digest already in place is kept and the old link
  removed. Does nothing when the S3 backend is configured.
  """
  def move_disk_bytes do
    case Application.get_env(:matara, :file_storage, {Matara.Files.Storage.Disk, []}) do
      {Matara.Files.Storage.Disk, _config} -> move_disk_bytes(Matara.Files.Storage.root())
      _other -> :ok
    end
  end

  defp move_disk_bytes(root) do
    target_dir = Path.join(root, "files")

    for floor_dir <- list(root),
        Regex.match?(@uuid, floor_dir),
        source_dir = Path.join(root, floor_dir),
        File.dir?(source_dir) do
      for sha256 <- list(source_dir), Regex.match?(@digest, sha256) do
        source = Path.join(source_dir, sha256)
        File.mkdir_p!(target_dir)

        # Link, then unlink: the bytes stay reachable at one path or both.
        case File.ln(source, Path.join(target_dir, sha256)) do
          :ok ->
            :ok

          {:error, :eexist} ->
            :ok

          {:error, reason} ->
            raise File.LinkError, existing: source, new: target_dir, reason: reason
        end

        File.rm!(source)
      end

      # Leave a directory that still holds anything else.
      File.rmdir(source_dir)
    end

    :ok
  end

  defp list(dir) do
    case File.ls(dir) do
      {:ok, names} -> names
      {:error, :enoent} -> []
      {:error, reason} -> raise File.Error, action: "list Files in", path: dir, reason: reason
    end
  end
end
