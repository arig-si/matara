defmodule MataraWeb.Work.TranscriptControllerTest do
  use MataraWeb.ConnCase, async: true

  alias Matara.AcceptanceFixtures
  alias Matara.Access.Scope
  alias Matara.Runtime

  setup %{conn: conn} do
    {user, _token} = AcceptanceFixtures.owner_fixture()
    scope = Matara.Accounts.scope_for_user(user)
    %{root_item_id: item} = work_order_fixture(scope)
    {:ok, _} = Runtime.append_transcript(Scope.system(), item, %{"turn" => 1, "jsonl" => "{}\n"})
    %{conn: log_in_user(conn, user), item: item}
  end

  describe "show" do
    test "renders the transcript as text", %{conn: conn, item: item} do
      conn = get(conn, ~p"/items/#{item}/transcript")
      assert response(conn, 200) == ~s({"kind":"attempt","attempt":1}\n{}\n)
      assert ["text/plain" <> _] = get_resp_header(conn, "content-type")
    end

    test "renders errors when the attempt is invalid", %{conn: conn, item: item} do
      conn = get(conn, ~p"/items/#{item}/transcript?attempt=0")
      assert json_response(conn, 422)["errors"] != %{}
    end

    test "redirects a visitor who is not logged in", %{item: item} do
      conn = get(Phoenix.ConnTest.build_conn(), ~p"/items/#{item}/transcript")
      assert redirected_to(conn) == ~p"/users/log-in"
    end
  end
end
