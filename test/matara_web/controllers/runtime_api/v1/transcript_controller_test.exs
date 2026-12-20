defmodule MataraWeb.RuntimeApi.V1.TranscriptControllerTest do
  use MataraWeb.ConnCase, async: true

  import OpenApiSpex.TestAssertions

  @create_attrs %{"turn" => 1, "jsonl" => "{}\n"}

  setup [:register_and_authorize_runtime, :authorize_runner]

  describe "create transcript" do
    test "renders the receipt when data is valid", %{conn: conn, item: item} do
      conn = post(conn, ~p"/runtime/v1/runner/transcript", JSON.encode!(@create_attrs))
      assert %{"work_item_id" => ^item, "turn" => 1} = json_response(conn, 200)["data"]
      assert_operation_response(conn, "append_transcript")
    end
  end
end
