defmodule MataraWeb.Rest.V1.SkillControllerTest do
  use MataraWeb.ConnCase, async: true

  import OpenApiSpex.TestAssertions

  alias Matara.ByID

  setup :register_and_authorize_owner
  setup :create_revision

  @moduletag :tmp_dir

  describe "index" do
    setup [:create_skill]

    test "lists all skills of a revision", %{conn: conn, revision: revision} do
      conn = get(conn, ~p"/rest/v1/revisions/#{revision}/skills")
      assert [%{"name" => "playbook"}] = json_response(conn, 200)["data"]
      assert_operation_response(conn, "list_skills")
    end
  end

  describe "create skill" do
    test "renders skill when data is valid", %{conn: conn, revision: revision, upload: upload} do
      conn =
        conn
        |> put_req_header("content-type", "multipart/form-data")
        |> post(~p"/rest/v1/revisions/#{revision}/skills", %{
          "name" => "playbook",
          "file" => upload
        })

      assert %{"name" => "playbook", "file_sha256" => _} = json_response(conn, 201)["data"]
      assert_operation_response(conn, "put_skill")
    end

    test "renders errors when data is invalid", %{conn: conn, revision: revision, upload: upload} do
      conn =
        conn
        |> put_req_header("content-type", "multipart/form-data")
        |> post(~p"/rest/v1/revisions/#{revision}/skills", %{"name" => "", "file" => upload})

      assert json_response(conn, 422)["errors"] != %{}
    end
  end

  describe "show skill" do
    setup [:create_skill]

    test "downloads the skill archive", %{conn: conn, revision: revision, upload: upload} do
      conn = get(conn, ~p"/rest/v1/revisions/#{revision}/skills/playbook")
      assert response(conn, 200) == File.read!(upload.path)
      assert ["application/gzip"] = get_resp_header(conn, "content-type")
    end
  end

  describe "delete skill" do
    setup [:create_skill]

    test "deletes chosen skill", %{conn: conn, revision: revision} do
      conn = delete(conn, ~p"/rest/v1/revisions/#{revision}/skills/playbook")
      assert %{"name" => "playbook"} = json_response(conn, 200)["data"]
      assert_operation_response(conn, "delete_skill")

      conn = get(conn, ~p"/rest/v1/revisions/#{revision}/skills")
      assert json_response(conn, 200)["data"] == []
    end
  end

  defp create_revision(%{tmp_dir: tmp_dir}) do
    path = Path.join(tmp_dir, "playbook.tar.gz")

    :ok =
      :erl_tar.create(String.to_charlist(path), [{~c"SKILL.md", "# Playbook\n"}], [:compressed])

    upload = %Plug.Upload{
      path: path,
      content_type: "application/gzip",
      filename: "playbook.tar.gz"
    }

    %{revision: floor_fixture().default_revision_id, upload: upload}
  end

  defp create_skill(%{scope: scope, revision: revision, upload: upload}) do
    {:ok, _} = ByID.put_skill(scope, revision, "playbook", upload)
    :ok
  end
end
