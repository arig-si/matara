defmodule MataraWeb.Rest.V1.ApprovalRequestControllerTest do
  use MataraWeb.ConnCase, async: true

  import Matara.AcceptanceFixtures

  setup do
    {user, _owner} = owner_fixture()
    %{runtime: runtime_fixture(user)}
  end

  test "approval routes require a bearer and refuse the runtime", %{runtime: runtime} do
    id = Ecto.UUID.generate()
    approval = "/approval-requests/#{id}"

    for {method, path} <- [
          {:get, "/approval-requests"},
          {:get, approval},
          {:put, approval <> "/answer"}
        ] do
      assert %{"errors" => %{"detail" => "Authentication required"}} =
               "invalid" |> request(method, path, %{}) |> json_response(401)

      assert %{"errors" => %{"detail" => detail}} =
               runtime |> request(method, path, %{}) |> json_response(403)

      assert detail =~ "Only a user can call this route."
    end
  end
end
