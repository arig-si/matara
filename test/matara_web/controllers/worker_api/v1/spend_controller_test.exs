defmodule MataraWeb.WorkerApi.V1.SpendControllerTest do
  use MataraWeb.ConnCase, async: true

  import OpenApiSpex.TestAssertions

  setup [:register_and_authorize_runtime, :authorize_runner]

  describe "create spend" do
    test "renders the Work Item's spend when data is valid", %{conn: conn, item: item} do
      conn = post(conn, ~p"/worker/v1/spend", JSON.encode!(%{"amount_nano" => 40}))

      assert %{"id" => ^item, "amount_nano" => 40, "spent_nano" => 40} =
               json_response(conn, 200)["data"]

      assert_operation_response(conn, "report_spend")
    end
  end
end
