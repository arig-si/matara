defmodule Matara.FloorsFixtures do
  @moduledoc false

  import Ecto.Query
  import ExUnit.Assertions

  alias Matara.ByID
  alias Matara.CrossContext
  alias Matara.Environment
  alias Matara.Floors
  alias Matara.Floors.Floor
  alias Matara.Floors.FloorFile
  alias Matara.Repo
  alias Matara.Revisions
  alias Matara.Revisions.Revision
  alias Matara.Revisions.Skill

  def unique_floor_name(name), do: "#{name} #{System.unique_integer([:positive])}"

  def deleted_floor(scope, name) do
    {:ok, %{id: floor}} = CrossContext.create_floor(scope, %{"name" => name})
    {:ok, _} = ByID.delete_floor(scope, floor)
    floor
  end

  def backdate(floor, minutes) do
    deleted_at = DateTime.shift(DateTime.utc_now(), minute: -minutes)
    Repo.update_all(from(f in Floor, where: f.id == ^floor), set: [deleted_at: deleted_at])
  end

  def text_upload(dir, text) do
    path = Path.join(dir, "#{text}.txt")
    File.write!(path, "#{text} #{System.unique_integer()}")
    %Plug.Upload{path: path, filename: "#{text}.txt", content_type: "text/plain"}
  end

  def skill_upload(dir, name) do
    path = Path.join(dir, "#{name}.tar.gz")
    skill = "# #{name} #{System.unique_integer()}\n"
    :ok = :erl_tar.create(String.to_charlist(path), [{~c"SKILL.md", skill}], [:compressed])
    %Plug.Upload{path: path, filename: "#{name}.tar.gz", content_type: "application/gzip"}
  end

  def put_skill_file!(scope, revision, name, upload) do
    {:ok, skill} = ByID.put_skill(scope, revision, name, upload)
    Revisions.get_skill_file!(scope, skill)
  end

  def stored_file(digest), do: Path.join([Environment.data_dir(), "files", digest])

  def floor_with_files(scope, dir, name) do
    {:ok, %{id: floor, default_revision_id: revision}} =
      CrossContext.create_floor(scope, %{"name" => name})

    assert {:ok, %{sha256: note}} = Floors.put_file(scope, floor, text_upload(dir, name))

    assert %{sha256: archive} =
             put_skill_file!(scope, revision, "playbook", skill_upload(dir, name))

    for digest <- [note, archive], do: assert(File.exists?(stored_file(digest)))
    {floor, [note, archive]}
  end

  def held_file_ids(floor) do
    floor_files = from f in FloorFile, where: f.floor_id == ^floor, select: f.file_id

    skills =
      from s in Skill,
        join: r in Revision,
        on: r.id == s.revision_id,
        where: r.floor_id == ^floor,
        select: s.file_id

    Repo.all(floor_files) ++ Repo.all(skills)
  end
end
