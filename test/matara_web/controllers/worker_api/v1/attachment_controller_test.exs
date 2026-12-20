defmodule MataraWeb.WorkerApi.V1.AttachmentControllerTest do
  use MataraWeb.ConnCase, async: true

  setup [:register_and_authorize_runtime, :authorize_runner]

  describe "show attachment" do
    test "renders not found for a File that is no input of the Work Item", %{conn: conn} do
      conn = get(conn, ~p"/worker/v1/attachments/#{String.duplicate("0", 64)}")
      assert response(conn, 404)
    end
  end
end
