defmodule Matara.Floors.FileOwnershipTest do
  use MataraWeb.ConnCase, async: false

  import Ecto.Query
  import Matara.AcceptanceFixtures, only: [owner_fixture: 0, request: 4, resource: 4]

  alias Matara.Access.Scope
  alias Matara.Accounts
  alias Matara.ByID
  alias Matara.CrossContext
  alias Matara.Files
  alias Matara.Floors
  alias Matara.Floors.Floor
  alias Matara.Floors.FloorFile
  alias Matara.Floors.UseCases.Files, as: FloorsFiles
  alias Matara.Repo
  alias Matara.Revisions
  alias Matara.Revisions.Revision
  alias Matara.Revisions.Skill

  setup %{tmp_dir: dir} do
    previous = System.get_env("MATARA_FILES_DIR")
    System.put_env("MATARA_FILES_DIR", Path.join(dir, "data"))

    on_exit(fn ->
      if previous,
        do: System.put_env("MATARA_FILES_DIR", previous),
        else: System.delete_env("MATARA_FILES_DIR")
    end)

    {owner, token} = owner_fixture()
    %{scope: Accounts.scope_for_user(owner), token: token}
  end

  @moduletag :tmp_dir

  test "the same bytes on two Floors survive deleting one Floor", %{
    scope: scope,
    token: token,
    tmp_dir: dir
  } do
    upload = text_upload(dir, "shared")
    %{"id" => first} = resource(token, :post, "/floors", %{"name" => "First"})
    %{"id" => second} = resource(token, :post, "/floors", %{"name" => "Second"})

    assert {:ok, %{sha256: digest, id: first_id}} = Floors.put_file(scope, first, upload)
    assert {:ok, %{sha256: ^digest, id: second_id}} = Floors.put_file(scope, second, upload)
    assert first_id != second_id
    assert {:ok, %{id: ^first_id}} = Floors.put_file(scope, first, upload)

    hard_delete(scope, first)
    assert File.exists?(stored(dir, digest))
    assert token |> request(:get, "/floors/#{second}/files/#{digest}", %{}) |> response(200)

    hard_delete(scope, second)
    refute File.exists?(stored(dir, digest))
  end

  test "deleting a Skill removes its archive bytes unless another row shares the digest", %{
    scope: scope,
    token: token,
    tmp_dir: dir
  } do
    %{"id" => floor, "default_revision_id" => revision} =
      resource(token, :post, "/floors", %{"name" => "Skills"})

    shared = skill_upload(dir, "shared")

    assert %{sha256: shared_digest} =
             put_skill_file!(scope, revision, "kept", shared)

    assert {:ok, %{sha256: ^shared_digest}} = Floors.put_file(scope, floor, shared)
    assert {:ok, %{name: "kept"}} = ByID.delete_skill(scope, revision, "kept")
    assert File.exists?(stored(dir, shared_digest))

    alone = skill_upload(dir, "alone")
    assert %{sha256: digest} = put_skill_file!(scope, revision, "gone", alone)
    assert File.exists?(stored(dir, digest))

    assert {:ok, %{name: "gone"}} =
             ByID.delete_skill(scope, revision, "gone")

    refute File.exists?(stored(dir, digest))
  end

  test "a fork's Skills keep working after the source Revision's Skill is deleted", %{
    scope: scope,
    token: token,
    tmp_dir: dir
  } do
    %{"default_revision_id" => source} = resource(token, :post, "/floors", %{"name" => "Fork"})
    upload = skill_upload(dir, "forked")
    assert %{sha256: digest} = put_skill_file!(scope, source, "playbook", upload)
    %{"id" => fork} = resource(token, :post, "/revisions/#{source}/fork", %{})

    assert {:ok, _} = ByID.delete_skill(scope, source, "playbook")
    assert File.exists?(stored(dir, digest))

    assert [%{"name" => "playbook", "file_sha256" => ^digest}] =
             resource(token, :get, "/revisions/#{fork}/skills", %{})

    assert token
           |> request(:get, "/revisions/#{fork}/skills/playbook", %{})
           |> response(200) == File.read!(upload.path)
  end

  test "deleting a File still held by a Floor File or a Skill is refused", %{
    scope: scope,
    token: token,
    tmp_dir: dir
  } do
    %{"id" => floor, "default_revision_id" => revision} =
      resource(token, :post, "/floors", %{"name" => "Held"})

    assert {:ok, floor_file} = Floors.put_file(scope, floor, text_upload(dir, "held"))

    assert %{sha256: digest} =
             put_skill_file!(scope, revision, "held", skill_upload(dir, "held"))

    skill_file_id =
      Repo.one!(from skill in Skill, where: skill.name == "held", select: skill.file_id)

    assert {:ok, skill_file} = Files.get_file(Scope.system(), skill_file_id)
    assert skill_file.sha256 == digest

    for file <- [floor_file, skill_file] do
      assert Files.delete_files(Scope.system(), [file]) == {:error, :held}
      assert File.exists?(stored(dir, file.sha256))
      assert {:ok, _} = Files.get_file(Scope.system(), file.id)
    end
  end

  test "deleting a Floor removes its Floor Files, Skills, Files and bytes", %{
    scope: scope,
    token: token,
    tmp_dir: dir
  } do
    {floor, digests} = floor_with_files(scope, token, dir, "Removed")
    file_ids = held_file_ids(floor)

    hard_delete(scope, floor)
    assert held_file_ids(floor) == []
    assert {:ok, %{}} == Files.get_files(Scope.system(), file_ids)
    for digest <- digests, do: refute(File.exists?(stored(dir, digest)))
  end

  test "the next hard delete finishes an interrupted one", %{
    scope: scope,
    token: token,
    tmp_dir: dir
  } do
    {floor, digests} = floor_with_files(scope, token, dir, "Interrupted")
    file_ids = held_file_ids(floor)
    assert {:ok, %{id: ^floor}} = ByID.delete_floor(scope, floor)

    floor |> FloorsFiles.delete_floor_files() |> FloorsFiles.delete_files()
    assert [_skill_file] = held_file_ids(floor)

    hard_delete(scope, floor)
    assert held_file_ids(floor) == []
    assert {:ok, %{}} == Files.get_files(Scope.system(), file_ids)
    for digest <- digests, do: refute(File.exists?(stored(dir, digest)))
  end

  test "the next hard delete finishes one interrupted after the Skills", %{
    scope: scope,
    token: token,
    tmp_dir: dir
  } do
    {floor, digests} = floor_with_files(scope, token, dir, "Halfway")
    file_ids = held_file_ids(floor)
    assert {:ok, %{id: ^floor}} = ByID.delete_floor(scope, floor)

    assert :ok = Revisions.delete_floor_skills(Scope.system(), floor)
    assert [_floor_file] = held_file_ids(floor)

    hard_delete(scope, floor)
    assert held_file_ids(floor) == []
    assert {:ok, %{}} == Files.get_files(Scope.system(), file_ids)
    for digest <- digests, do: refute(File.exists?(stored(dir, digest)))
  end

  test "the hard delete removes shared bytes only when no other File uses them", %{
    scope: scope,
    token: token,
    tmp_dir: dir
  } do
    %{"id" => floor, "default_revision_id" => revision} =
      resource(token, :post, "/floors", %{"name" => "Sharing"})

    %{"id" => other} = resource(token, :post, "/floors", %{"name" => "Other"})
    shared = skill_upload(dir, "shared")

    assert %{sha256: digest} = put_skill_file!(scope, revision, "shared", shared)
    assert {:ok, %{sha256: ^digest}} = Floors.put_file(scope, floor, shared)
    assert {:ok, %{sha256: ^digest}} = Floors.put_file(scope, other, shared)

    hard_delete(scope, floor)
    assert File.exists?(stored(dir, digest))

    hard_delete(scope, other)
    refute File.exists?(stored(dir, digest))
  end

  test "the hard delete keeps the Skills of a Floor that is not deleted", %{
    scope: scope,
    token: token,
    tmp_dir: dir
  } do
    {floor, digests} = floor_with_files(scope, token, dir, "Live")
    file_ids = held_file_ids(floor)

    assert {:error, :not_found} = CrossContext.hard_delete_floor(Scope.system(), floor)
    assert held_file_ids(floor) == file_ids
    for digest <- digests, do: assert(File.exists?(stored(dir, digest)))
  end

  test "only the system scope deletes a Floor's Skills", %{
    scope: scope,
    token: token,
    tmp_dir: dir
  } do
    {floor, _digests} = floor_with_files(scope, token, dir, "Guarded")
    file_ids = held_file_ids(floor)

    assert {:error, :forbidden} = Revisions.delete_floor_skills(scope, floor)
    assert held_file_ids(floor) == file_ids
  end

  test "the database refuses to delete a Floor that still has a Floor File", %{
    scope: scope,
    token: token,
    tmp_dir: dir
  } do
    %{"id" => floor} = resource(token, :post, "/floors", %{"name" => "Refused"})
    assert {:ok, _} = Floors.put_file(scope, floor, text_upload(dir, "refused"))

    assert_raise Postgrex.Error, ~r/foreign_key_violation/, fn ->
      Repo.transact(fn -> {:ok, Repo.delete_all(from f in Floor, where: f.id == ^floor)} end)
    end

    assert Repo.exists?(from f in Floor, where: f.id == ^floor)
  end

  defp hard_delete(scope, floor) do
    if Repo.exists?(from f in Floor, where: f.id == ^floor and is_nil(f.deleted_at)),
      do: assert({:ok, %{id: ^floor}} = ByID.delete_floor(scope, floor))

    deleted_at = DateTime.shift(DateTime.utc_now(), hour: -13)
    Repo.update_all(from(f in Floor, where: f.id == ^floor), set: [deleted_at: deleted_at])
    assert {:ok, ^floor} = CrossContext.hard_delete_floor(Scope.system(), floor)
    refute Repo.exists?(from f in Floor, where: f.id == ^floor)
  end

  defp floor_with_files(scope, token, dir, name) do
    %{"id" => floor, "default_revision_id" => revision} =
      resource(token, :post, "/floors", %{"name" => name})

    assert {:ok, %{sha256: note}} = Floors.put_file(scope, floor, text_upload(dir, name))

    assert %{sha256: archive} =
             put_skill_file!(scope, revision, "playbook", skill_upload(dir, name))

    for digest <- [note, archive], do: assert(File.exists?(stored(dir, digest)))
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

  defp stored(dir, digest), do: Path.join([dir, "data", "files", digest])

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
