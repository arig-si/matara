defmodule Matara.Floors.FileOwnershipTest do
  # Points MATARA_FILES_DIR at a private directory to inspect stored bytes.
  use MataraWeb.ConnCase, async: false

  import Matara.AcceptanceFixtures, only: [owner_fixture: 0, request: 4, resource: 4]

  alias Matara.Accounts.Scope
  alias Matara.Floors

  setup %{tmp_dir: dir} do
    previous = System.get_env("MATARA_FILES_DIR")
    System.put_env("MATARA_FILES_DIR", Path.join(dir, "data"))

    on_exit(fn ->
      if previous,
        do: System.put_env("MATARA_FILES_DIR", previous),
        else: System.delete_env("MATARA_FILES_DIR")
    end)

    {owner, token} = owner_fixture()
    %{scope: Scope.for_user(owner), token: token}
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

    assert {:ok, _} = Floors.delete_floor(scope, first)
    assert File.exists?(stored(dir, digest))
    assert token |> request(:get, "/floors/#{second}/files/#{digest}", %{}) |> response(200)

    assert {:ok, _} = Floors.delete_floor(scope, second)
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

    assert {:ok, %{file_sha256: shared_digest}} =
             Floors.put_skill(scope, revision, "kept", shared)

    assert {:ok, %{sha256: ^shared_digest}} = Floors.put_file(scope, floor, shared)
    assert {:ok, %{name: "kept"}} = Floors.delete_skill(scope, revision, "kept")
    assert File.exists?(stored(dir, shared_digest))

    alone = skill_upload(dir, "alone")
    assert {:ok, %{file_sha256: digest}} = Floors.put_skill(scope, revision, "gone", alone)
    assert File.exists?(stored(dir, digest))

    assert {:ok, %{name: "gone", file_sha256: ^digest}} =
             Floors.delete_skill(scope, revision, "gone")

    refute File.exists?(stored(dir, digest))
  end

  test "a fork's Skills keep working after the source Revision's Skill is deleted", %{
    scope: scope,
    token: token,
    tmp_dir: dir
  } do
    %{"default_revision_id" => source} = resource(token, :post, "/floors", %{"name" => "Fork"})
    upload = skill_upload(dir, "forked")
    assert {:ok, %{file_sha256: digest}} = Floors.put_skill(scope, source, "playbook", upload)
    %{"id" => fork} = resource(token, :post, "/revisions/#{source}/fork", %{})

    assert {:ok, _} = Floors.delete_skill(scope, source, "playbook")
    assert File.exists?(stored(dir, digest))

    assert [%{"name" => "playbook", "file_sha256" => ^digest}] =
             resource(token, :get, "/revisions/#{fork}/skills", %{})

    assert token
           |> request(:get, "/revisions/#{fork}/skills/playbook", %{})
           |> response(200) == File.read!(upload.path)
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
end
