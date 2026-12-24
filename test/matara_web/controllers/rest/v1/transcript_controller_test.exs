defmodule MataraWeb.Rest.V1.TranscriptControllerTest do
  use MataraWeb.ConnCase, async: true

  setup :register_and_authorize_owner

  setup %{scope: scope} do
    %{root_item_id: item} = work_order_fixture(scope)
    transcript_part_fixture(item)
    %{item: item}
  end

  describe "show" do
    test "renders the transcript as text", %{conn: conn, item: item} do
      conn = get(conn, ~p"/rest/v1/items/#{item}/transcript")
      assert response(conn, 200) == ~s({"kind":"attempt","attempt":1}\n{}\n)
      assert ["text/plain" <> _] = get_resp_header(conn, "content-type")
    end

    test "renders errors when the attempt is invalid", %{conn: conn, item: item} do
      conn = get(conn, ~p"/rest/v1/items/#{item}/transcript?attempt=0")
      assert json_response(conn, 422)["errors"] != %{}
    end
  end
end
