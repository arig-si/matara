defmodule Matara.FilesTest do
  use Matara.DataCase, async: true

  import Ecto.Query

  alias Matara.AcceptanceFixtures
  alias Matara.Access.Scope
  alias Matara.Accounts
  alias Matara.ByID
  alias Matara.CrossContext
  alias Matara.Environment
  alias Matara.Files
  alias Matara.Floors
  alias Matara.Revisions
  alias Matara.Revisions.Skill

  @id Ecto.UUID.generate()
  @digest String.duplicate("a", 64)

  defp calls(scope) do
    [
      fn -> Files.fetch_file(scope, @id) end,
      fn -> Files.get_files(scope, [@id]) end,
      fn -> Files.copy_files(scope, [@id]) end,
      fn -> Files.delete_files(scope, [%{id: @id, sha256: @digest}]) end,
      fn -> Files.stream_file(scope, %{sha256: @digest}, nil, fn _, acc -> acc end) end,
      fn -> Files.with_uploads(scope, [], fn _batch -> :ok end) end,
      fn -> Files.with_upload(scope, "/nonexistent", "text/plain", fn _ -> :ok end) end,
      fn -> Files.register_uploads(scope, {[], fn _ -> :ok end}) end
    ]
  end

  test "refuses a user scope" do
    scope = %Scope{kind: :user, subject_id: Ecto.UUID.generate(), role: :owner}

    for call <- calls(scope), do: assert(call.() == {:error, :forbidden})
  end

  test "refuses a runner scope" do
    scope = %Scope{
      kind: :runner,
      subject_id: Ecto.UUID.generate()
    }

    for call <- calls(scope), do: assert(call.() == {:error, :forbidden})
  end

  test "serves the system scope" do
    assert {:ok, %{}} = Files.get_files(Scope.system(), [@id])
    assert {:error, :not_found} = Files.fetch_file(Scope.system(), @id)
    assert {:error, :not_found} = Files.copy_files(Scope.system(), [@id])
  end

  test "refreshing the system scope returns it as is" do
    assert {:ok, Scope.system()} == CrossContext.refresh_scope(Scope.system())
  end

  defp file_ownership_scope(_ctx) do
    %{scope: Accounts.scope_for_user(AcceptanceFixtures.user(:owner))}
  end

  defp stored(digest), do: Path.join([Environment.data_dir(), "files", digest])

  defp skill_upload(dir, name) do
    path = Path.join(dir, "#{name}.tar.gz")
    skill = "# #{name} #{System.unique_integer()}\n"
    :ok = :erl_tar.create(String.to_charlist(path), [{~c"SKILL.md", skill}], [:compressed])
    %Plug.Upload{path: path, filename: "#{name}.tar.gz", content_type: "application/gzip"}
  end

  defp text_upload(dir, text) do
    path = Path.join(dir, "#{text}.txt")
    File.write!(path, "#{text} #{System.unique_integer()}")
    %Plug.Upload{path: path, filename: "#{text}.txt", content_type: "text/plain"}
  end

  defp put_skill_file!(scope, revision, name, upload) do
    {:ok, skill} = ByID.put_skill(scope, revision, name, upload)
    Revisions.get_skill_file!(scope, skill)
  end

  describe "delete_files/2" do
    @describetag :tmp_dir
    setup :file_ownership_scope

    test "deleting a File still held by a Floor File or a Skill is refused", %{
      scope: scope,
      tmp_dir: dir
    } do
      {:ok, %{id: floor, default_revision_id: revision}} =
        CrossContext.create_floor(scope, %{"name" => "Held"})

      assert {:ok, floor_file} = Floors.put_file(scope, floor, text_upload(dir, "held"))

      assert %{sha256: digest} =
               put_skill_file!(scope, revision, "held", skill_upload(dir, "held"))

      skill_file_id =
        Repo.one!(from skill in Skill, where: skill.name == "held", select: skill.file_id)

      assert {:ok, skill_file} = Files.fetch_file(Scope.system(), skill_file_id)
      assert skill_file.sha256 == digest

      for file <- [floor_file, skill_file] do
        assert Files.delete_files(Scope.system(), [file]) == {:error, :held}
        assert File.exists?(stored(file.sha256))
        assert {:ok, _} = Files.fetch_file(Scope.system(), file.id)
      end
    end
  end
end
