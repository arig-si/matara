defmodule MataraWeb.WorkerApi.V1.SpendControllerTest do
  use MataraWeb.ConnCase, async: true

  import OpenApiSpex.TestAssertions

  setup [:register_and_authorize_runtime, :authorize_runner]

  describe "create spend" do
    test "renders the Work Item with its spend when data is valid", %{conn: conn, item: item} do
      conn = post(conn, ~p"/worker/v1/spend", JSON.encode!(%{"amount_nano" => 40}))

      assert %{"id" => ^item, "spent_nano" => 40} = json_response(conn, 200)["data"]

      assert_operation_response(conn, "report_spend")
    end
  end
end
