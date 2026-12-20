defmodule Matara.Floors.FileOwnershipTest do
  use Matara.DataCase, async: true

  import Ecto.Query

  alias Matara.AcceptanceFixtures
  alias Matara.Accounts
  alias Matara.ByID
  alias Matara.CrossContext
  alias Matara.Environment
  alias Matara.Floors
  alias Matara.Floors.FloorFile
  alias Matara.Repo
  alias Matara.Revisions
  alias Matara.Revisions.Revision
  alias Matara.Revisions.Skill

  @moduletag :tmp_dir

  setup do
    %{scope: Accounts.scope_for_user(AcceptanceFixtures.user(:owner))}
  end

  test "deleting a Skill removes its archive bytes unless another row shares the digest", %{
    scope: scope,
    tmp_dir: dir
  } do
    {:ok, %{id: floor, default_revision_id: revision}} =
      CrossContext.create_floor(scope, %{"name" => "Skills"})

    shared = skill_upload(dir, "shared")

    assert %{sha256: shared_digest} =
             put_skill_file!(scope, revision, "kept", shared)

    assert {:ok, %{sha256: ^shared_digest}} = Floors.put_file(scope, floor, shared)
    assert {:ok, %{name: "kept"}} = ByID.delete_skill(scope, revision, "kept")
    assert File.exists?(stored(shared_digest))

    alone = skill_upload(dir, "alone")
    assert %{sha256: digest} = put_skill_file!(scope, revision, "gone", alone)
    assert File.exists?(stored(digest))

    assert {:ok, %{name: "gone"}} =
             ByID.delete_skill(scope, revision, "gone")

    refute File.exists?(stored(digest))
  end

  test "a fork's Skills keep working after the source Revision's Skill is deleted", %{
    scope: scope,
    tmp_dir: dir
  } do
    {:ok, %{default_revision_id: source}} = CrossContext.create_floor(scope, %{"name" => "Fork"})
    upload = skill_upload(dir, "forked")
    assert %{sha256: digest} = put_skill_file!(scope, source, "playbook", upload)
    {:ok, %{id: fork}} = Revisions.fork_revision(scope, source)

    assert {:ok, _} = ByID.delete_skill(scope, source, "playbook")
    assert File.exists?(stored(digest))

    assert {:ok, %{data: [%{name: "playbook", file_sha256: ^digest}]}} =
             Revisions.list_skills(scope, fork, %{})

    file = Revisions.get_skill_file!(scope, Revisions.get_skill!(scope, fork, "playbook"))
    expected = File.read!(upload.path)

    assert {:ok, ^expected} =
             Floors.stream_file(file, "", fn chunk, acc -> {:cont, acc <> chunk} end)
  end

  test "only the system scope deletes a Floor's Skills", %{scope: scope, tmp_dir: dir} do
    {floor, _digests} = floor_with_files(scope, dir, "Guarded")
    file_ids = held_file_ids(floor)

    assert {:error, :forbidden} = Revisions.delete_floor_skills(scope, floor)
    assert held_file_ids(floor) == file_ids
  end

  defp floor_with_files(scope, dir, name) do
    {:ok, %{id: floor, default_revision_id: revision}} =
      CrossContext.create_floor(scope, %{"name" => name})

    assert {:ok, %{sha256: note}} = Floors.put_file(scope, floor, text_upload(dir, name))

    assert %{sha256: archive} =
             put_skill_file!(scope, revision, "playbook", skill_upload(dir, name))

    for digest <- [note, archive], do: assert(File.exists?(stored(digest)))
    {floor, [note, archive]}
  end

  defp held_file_ids(floor) do
    floor_files = from f in FloorFile, where: f.floor_id == ^floor, select: f.file_id

    skills =
      from s in Skill,
        join: r in Revision,
        on: r.id == s.revision_id,
        where: r.floor_id == ^floor,
        select: s.file_id

    Repo.all(floor_files) ++ Repo.all(skills)
  end

  defp stored(digest), do: Path.join([Environment.data_dir(), "files", digest])

  defp text_upload(dir, text) do
    path = Path.join(dir, "#{text}.txt")
    File.write!(path, "#{text} #{System.unique_integer()}")
    %Plug.Upload{path: path, filename: "#{text}.txt", content_type: "text/plain"}
  end

  defp skill_upload(dir, name) do
    path = Path.join(dir, "#{name}.tar.gz")
    skill = "# #{name} #{System.unique_integer()}\n"
    :ok = :erl_tar.create(String.to_charlist(path), [{~c"SKILL.md", skill}], [:compressed])
    %Plug.Upload{path: path, filename: "#{name}.tar.gz", content_type: "application/gzip"}
  end

  defp put_skill_file!(scope, revision, name, upload) do
    {:ok, skill} = ByID.put_skill(scope, revision, name, upload)
    Revisions.get_skill_file!(scope, skill)
  end
end
