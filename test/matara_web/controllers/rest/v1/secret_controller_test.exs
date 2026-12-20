defmodule MataraWeb.Rest.V1.SecretControllerTest do
  use MataraWeb.ConnCase, async: true

  import Matara.AcceptanceFixtures
  import OpenApiSpex.TestAssertions

  setup do
    {_owner, token} = owner_fixture()
    %{"id" => floor} = resource(token, :post, "/floors", %{"name" => "Sales Floor"})
    %{token: token, path: "/floors/#{floor}/secrets"}
  end

  test "only an Owner creates, replaces and deletes a Floor secret", %{token: token, path: path} do
    secret = path <> "/crm-token"
    admin = user_token(user(:admin)).token
    viewer = user_token(user(:viewer)).token
    assert admin |> request(:put, secret, %{"value" => "Bearer denied"}) |> json_response(403)

    put = request(token, :put, secret, %{"value" => "Bearer first"})

    assert %{"data" => %{"name" => "crm-token", "last_set_at" => at} = metadata} =
             json_response(put, 200)

    assert map_size(metadata) == 2
    assert {:ok, _, 0} = DateTime.from_iso8601(at)
    assert_operation_response(put, "set_secret")
    assert admin |> request(:put, secret, %{"value" => "Bearer denied"}) |> json_response(403)
    assert admin |> request(:delete, secret) |> json_response(403)

    assert viewer |> request(:get, path) |> json_response(200) == %{
             "data" => [metadata],
             "next_after" => nil
           }

    updated = resource(token, :put, secret, %{"value" => "Bearer replacement"})
    assert updated["last_set_at"] > at
    assert resource(token, :delete, secret) == updated
    assert_error_sent 404, fn -> request(token, :delete, secret) end

    assert token |> request(:get, path) |> json_response(200) == %{
             "data" => [],
             "next_after" => nil
           }
  end

  test "invalid bodies and names are rejected without retaining or echoing submitted values", %{
    token: token,
    path: path
  } do
    sentinel = "Bearer crm fixture private value"

    for body <- [
          %{"value" => sentinel <> "\n"},
          %{"value" => [sentinel]},
          %{"value" => sentinel, "extra" => sentinel},
          %{}
        ] do
      conn = request(token, :put, path <> "/crm-token", body)
      assert %{"errors" => %{"value" => [_]}} = json_response(conn, 422)
      refute conn.resp_body =~ sentinel
      refute inspect(conn) =~ sentinel
    end

    malformed =
      build_conn()
      |> put_req_header("authorization", "Bearer #{token}")
      |> put_req_header("content-type", "application/json")
      |> put("/rest/v1" <> path <> "/crm-token", ~s({"value":"#{sentinel}",))

    assert %{"errors" => %{"detail" => "Malformed request"}} = json_response(malformed, 400)
    refute inspect(malformed) =~ sentinel

    encoded_path = String.replace(path, "/secrets", "/se%63rets") <> "/crm-token"
    encoded = request(token, :put, encoded_path, %{"value" => sentinel})
    assert %{"data" => %{"name" => "crm-token"}} = json_response(encoded, 200)
    refute inspect(encoded) =~ sentinel

    repeated =
      build_conn()
      |> put_req_header("authorization", "Bearer #{token}")
      |> put_req_header("content-type", "application/json")
      |> put("/rest/v1" <> path <> "/crm-token", ~s({"value":"#{sentinel}","value":"second"}))

    assert %{"errors" => %{"value" => [_]}} = json_response(repeated, 422)
    refute inspect(repeated) =~ sentinel
  end
end
