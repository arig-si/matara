defmodule MataraWeb.Rest.V1.OrderControllerTest do
  use MataraWeb.ConnCase, async: true

  import Matara.AcceptanceFixtures

  test "a malformed path ID is a bad request" do
    {_, owner} = owner_fixture()

    assert_error_sent 400, fn -> request(owner, :get, "/orders/nonsense", %{}) end
  end
end
