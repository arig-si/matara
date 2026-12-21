defmodule MataraWeb.Floors.FileControllerTest do
  use MataraWeb.ConnCase, async: true

  alias Matara.AcceptanceFixtures
  alias Matara.Floors

  @moduletag :tmp_dir

  setup %{conn: conn, tmp_dir: tmp_dir} do
    {user, _token} = AcceptanceFixtures.owner_fixture()
    scope = Matara.Accounts.scope_for_user(user)
    path = Path.join(tmp_dir, "notes.txt")
    File.write!(path, "notes")
    upload = %Plug.Upload{path: path, content_type: "text/plain", filename: "notes.txt"}
    floor = floor_fixture().id
    {:ok, %{sha256: sha256}} = Floors.put_file(scope, floor, upload)
    %{conn: log_in_user(conn, user), floor: floor, sha256: sha256}
  end

  describe "show" do
    test "downloads the file", %{conn: conn, floor: floor, sha256: sha256} do
      conn = get(conn, ~p"/floors/#{floor}/files/#{sha256}")
      assert response(conn, 200) == "notes"
      assert get_resp_header(conn, "etag") == [~s("#{sha256}")]
    end

    test "renders 404 for an unknown file", %{conn: conn, floor: floor} do
      conn = get(conn, ~p"/floors/#{floor}/files/#{String.duplicate("0", 64)}")
      assert json_response(conn, 404)
    end

    test "redirects a visitor who is not logged in", %{floor: floor, sha256: sha256} do
      conn = get(Phoenix.ConnTest.build_conn(), ~p"/floors/#{floor}/files/#{sha256}")
      assert redirected_to(conn) == ~p"/users/log-in"
    end
  end
end
