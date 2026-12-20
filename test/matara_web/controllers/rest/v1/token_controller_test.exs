defmodule MataraWeb.Rest.V1.TokenControllerTest do
  use MataraWeb.ConnCase, async: true

  import Matara.AcceptanceFixtures
  import OpenApiSpex.TestAssertions

  test "revocation requires an admin and exposes only token metadata" do
    {_, owner} = owner_fixture()
    viewer = user(:viewer)
    %{id: id, token: token} = user_token(viewer)

    assert token |> request(:delete, "/tokens/#{id}") |> json_response(403)

    revoked = request(owner, :delete, "/tokens/#{id}")

    assert %{"data" => %{"id" => ^id, "kind" => "user", "subject_id" => subject_id}} =
             json_response(revoked, 200)

    assert subject_id == viewer.id
    assert_operation_response(revoked, "revoke_token")
    assert owner |> request(:delete, "/tokens/#{id}") |> json_response(404)

    denied = request(token, :get, "/floors")
    assert get_resp_header(denied, "www-authenticate") == ["Bearer"]
    assert json_response(denied, 401)
    assert_operation_response(denied, "list_floors")
  end
end
