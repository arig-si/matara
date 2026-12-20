defmodule MataraWeb.Rest.V1.FileControllerTest do
  use MataraWeb.ConnCase, async: true

  import OpenApiSpex.TestAssertions

  alias Matara.Floors

  setup :register_and_authorize_owner
  setup :create_floor

  @moduletag :tmp_dir

  describe "index" do
    setup [:create_file]

    test "lists all files of a floor", %{conn: conn, floor: floor, sha256: sha256} do
      conn = get(conn, ~p"/rest/v1/floors/#{floor}/files")
      assert [%{"sha256" => ^sha256}] = json_response(conn, 200)["data"]
      assert_operation_response(conn, "list_files")
    end
  end

  describe "create file" do
    test "renders file when data is valid", %{conn: conn, floor: floor, upload: upload} do
      conn =
        conn
        |> put_req_header("content-type", "multipart/form-data")
        |> post(~p"/rest/v1/floors/#{floor}/files", %{"file" => upload})

      assert %{"sha256" => _, "size" => 5} = json_response(conn, 201)["data"]
      assert_operation_response(conn, "put_file")
    end

    test "renders errors when data is invalid", %{conn: conn, floor: floor} do
      conn =
        conn
        |> put_req_header("content-type", "multipart/form-data")
        |> post(~p"/rest/v1/floors/#{floor}/files", %{"file" => "not a file"})

      assert json_response(conn, 422)["errors"] != %{}
    end
  end

  describe "show file" do
    setup [:create_file]

    test "downloads the file", %{conn: conn, floor: floor, sha256: sha256} do
      conn = get(conn, ~p"/rest/v1/floors/#{floor}/files/#{sha256}")
      assert response(conn, 200) == "notes"
      assert get_resp_header(conn, "etag") == [~s("#{sha256}")]
    end

    test "renders 404 for an unknown file", %{conn: conn, floor: floor} do
      conn = get(conn, ~p"/rest/v1/floors/#{floor}/files/#{String.duplicate("0", 64)}")
      assert json_response(conn, 404)
    end
  end

  defp create_floor(%{tmp_dir: tmp_dir}) do
    path = Path.join(tmp_dir, "notes.txt")
    File.write!(path, "notes")
    upload = %Plug.Upload{path: path, content_type: "text/plain", filename: "notes.txt"}
    %{floor: floor_fixture().id, upload: upload}
  end

  defp create_file(%{scope: scope, floor: floor, upload: upload}) do
    {:ok, %{sha256: sha256}} = Floors.put_file(scope, floor, upload)
    %{sha256: sha256}
  end
end
