defmodule Matara.FilesUpgradeTest do
  use ExUnit.Case, async: false

  alias Ecto.Adapters.Postgres
  alias Ecto.Migrator
  alias Matara.Repo

  @cutover 20_261_203_000_000

  @tag :tmp_dir
  test "the Files upgrade gives each File one owner and moves Disk bytes by digest", %{
    tmp_dir: dir
  } do
    config =
      Keyword.merge(Repo.config(),
        database: "matara_files_upgrade_#{Ecto.UUID.generate()}",
        pool: DBConnection.ConnectionPool,
        pool_size: 2
      )

    assert :ok = Postgres.storage_up(config)
    on_exit(fn -> assert :ok = Postgres.storage_down(config) end)
    repo = start_supervised!({Repo, Keyword.merge(config, name: nil, url: nil)})
    Repo.put_dynamic_repo(repo)

    root = Path.join(dir, "data")
    previous = System.get_env("MATARA_FILES_DIR")
    System.put_env("MATARA_FILES_DIR", root)

    on_exit(fn ->
      if previous,
        do: System.put_env("MATARA_FILES_DIR", previous),
        else: System.delete_env("MATARA_FILES_DIR")
    end)

    Migrator.run(Repo, :up, to_exclusive: @cutover, log: false)

    first = insert("floors", %{name: "First", top_group_name: "Team"})
    second = insert("floors", %{name: "Second", top_group_name: "Team"})
    revision = insert("revisions", %{floor_id: first, number: 1})
    archive = digest("archive")
    note = digest("note")

    archive_file =
      insert("files", %{floor_id: first, sha256: archive, media_type: "application/gzip", size: 7})

    first_note =
      insert("files", %{floor_id: first, sha256: note, media_type: "text/plain", size: 4})

    second_note =
      insert("files", %{floor_id: second, sha256: note, media_type: "text/plain", size: 4})

    skill =
      insert("skills", %{
        floor_id: first,
        revision_id: revision,
        name: "playbook",
        file_sha256: archive
      })

    for {floor, sha256} <- [{first, archive}, {first, note}, {second, note}] do
      path = Path.join([root, Ecto.UUID.load!(floor), sha256])
      File.mkdir_p!(Path.dirname(path))
      File.write!(path, sha256)
    end

    File.mkdir_p!(Path.join(root, "files"))
    File.ln!(Path.join([root, Ecto.UUID.load!(second), note]), Path.join([root, "files", note]))

    assert Migrator.run(Repo, :up, to: @cutover, log: false) == [@cutover]

    assert rows("SELECT id, floor_id, file_id, sha256 FROM floor_files ORDER BY sha256, floor_id") ==
             Enum.sort_by(
               [
                 [archive_file, first, archive_file, archive],
                 [first_note, first, first_note, note],
                 [second_note, second, second_note, note]
               ],
               &{Enum.at(&1, 3), Enum.at(&1, 1)}
             )

    assert [[skill_file]] = rows("SELECT file_id FROM skills WHERE id = $1", [skill])
    refute skill_file in [archive_file, first_note, second_note]

    assert rows("SELECT sha256, media_type, size FROM files WHERE id = $1", [skill_file]) ==
             [[archive, "application/gzip", 7]]

    assert rows("SELECT count(*) FROM files") == [[4]]

    assert columns("files") == ~w(id media_type sha256 size)
    assert columns("skills") == ~w(file_id id name revision_id)

    for sha256 <- [archive, note] do
      assert File.read!(Path.join([root, "files", sha256])) == sha256
    end

    assert File.ls!(root) == ["files"]

    assert move_disk_bytes() == :ok
    assert Enum.sort(File.ls!(Path.join(root, "files"))) == Enum.sort([archive, note])

    assert_raise Postgrex.Error, ~r/foreign_key_violation/, fn ->
      Repo.query!("DELETE FROM files WHERE id = $1", [skill_file])
    end

    for {table, id} <- [{"floors", first}, {"floors", second}, {"revisions", revision}] do
      assert_raise Postgrex.Error, ~r/foreign_key_violation/, fn ->
        Repo.query!("DELETE FROM #{table} WHERE id = $1", [id])
      end
    end

    Repo.query!("DELETE FROM skills WHERE id = $1", [skill])
    Repo.query!("DELETE FROM floor_files WHERE floor_id = $1", [second])
    Repo.query!("DELETE FROM floors WHERE id = $1", [second])
    assert rows("SELECT count(*) FROM files") == [[4]]
    assert rows("SELECT count(*) FROM floor_files") == [[2]]

    legacy = Path.join([root, Ecto.UUID.generate(), note])
    File.mkdir_p!(Path.dirname(legacy))
    File.write!(legacy, note)
    storage = Application.get_env(:matara, :file_storage)
    Application.put_env(:matara, :file_storage, {Matara.Files.Storage.S3, []})

    try do
      assert move_disk_bytes() == :ok
      assert File.exists?(legacy)
    after
      if storage,
        do: Application.put_env(:matara, :file_storage, storage),
        else: Application.delete_env(:matara, :file_storage)
    end
  end

  defp move_disk_bytes,
    do: apply(Module.concat(Matara.Repo.Migrations, MoveFilesOutOfFloors), :move_disk_bytes, [])

  defp digest(text), do: Base.encode16(:crypto.hash(:sha256, text), case: :lower)
  defp rows(sql, params \\ []), do: Repo.query!(sql, params).rows

  defp columns(table) do
    "SELECT column_name FROM information_schema.columns WHERE table_name = $1 ORDER BY 1"
    |> rows([table])
    |> List.flatten()
  end

  defp insert(table, attrs) do
    {1, [%{id: id}]} = Repo.insert_all(table, [attrs], returning: [:id])
    id
  end
end
