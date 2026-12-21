defmodule Matara.Revisions.UseCases.SkillsTest do
  use Matara.DataCase, async: true

  import Matara.FloorsFixtures

  alias Matara.AcceptanceFixtures
  alias Matara.Accounts
  alias Matara.ByID
  alias Matara.CrossContext
  alias Matara.Floors
  alias Matara.Revisions

  @moduletag :tmp_dir

  setup do
    %{scope: Accounts.scope_for_user(AcceptanceFixtures.user(:owner))}
  end

  describe "delete_skill/2" do
    test "removes its archive bytes unless another row shares the digest", %{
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
      assert File.exists?(stored_file(shared_digest))

      alone = skill_upload(dir, "alone")
      assert %{sha256: digest} = put_skill_file!(scope, revision, "gone", alone)
      assert File.exists?(stored_file(digest))

      assert {:ok, %{name: "gone"}} =
               ByID.delete_skill(scope, revision, "gone")

      refute File.exists?(stored_file(digest))
    end

    test "a fork's Skills keep working after the source Revision's Skill is deleted", %{
      scope: scope,
      tmp_dir: dir
    } do
      {:ok, %{default_revision_id: source}} =
        CrossContext.create_floor(scope, %{"name" => "Fork"})

      upload = skill_upload(dir, "forked")
      assert %{sha256: digest} = put_skill_file!(scope, source, "playbook", upload)
      {:ok, %{id: fork}} = Revisions.fork_revision(scope, source)

      assert {:ok, _} = ByID.delete_skill(scope, source, "playbook")
      assert File.exists?(stored_file(digest))

      assert {:ok, %{data: [%{name: "playbook", file_sha256: ^digest}]}} =
               Revisions.list_skills(scope, fork, %{})

      file = Revisions.get_skill_file!(scope, Revisions.get_skill!(scope, fork, "playbook"))
      expected = File.read!(upload.path)

      assert {:ok, ^expected} =
               Floors.stream_file(file, "", fn chunk, acc -> {:cont, acc <> chunk} end)
    end
  end

  describe "delete_floor_skills/2" do
    test "is refused to anyone but the system", %{scope: scope, tmp_dir: dir} do
      {floor, _digests} = floor_with_files(scope, dir, "Guarded")
      file_ids = held_file_ids(floor)

      assert {:error, :forbidden} = Revisions.delete_floor_skills(scope, floor)
      assert held_file_ids(floor) == file_ids
    end
  end
end
