defmodule MataraWeb.Rest.V1.SecretControllerTest do
  use MataraWeb.ConnCase, async: true

  import Matara.AcceptanceFixtures
  import OpenApiSpex.TestAssertions

  alias Matara.Floors

  @update_attrs %{"value" => "Bearer replacement"}
  @invalid_attrs %{"value" => nil}
  @sentinel "Bearer crm fixture private value"

  setup :register_and_authorize_owner
  setup :create_floor

  describe "index" do
    setup [:create_secret]

    test "lists all secrets without their values", %{conn: conn, floor: floor} do
      conn = get(conn, ~p"/rest/v1/floors/#{floor}/secrets")

      assert [%{"name" => "crm-token", "last_set_at" => _} = secret] =
               json_response(conn, 200)["data"]

      assert map_size(secret) == 2
      assert_operation_response(conn, "list_secrets")
    end
  end

  describe "update secret" do
    test "renders secret when data is valid", %{conn: conn, floor: floor} do
      conn =
        put(conn, ~p"/rest/v1/floors/#{floor}/secrets/crm-token", JSON.encode!(@update_attrs))

      assert %{"name" => "crm-token", "last_set_at" => _} = json_response(conn, 200)["data"]
      assert_operation_response(conn, "set_secret")
    end

    test "renders errors without the value when data is invalid", %{
      conn: conn,
      token: token,
      floor: floor
    } do
      for attrs <- [
            @invalid_attrs,
            %{"value" => @sentinel <> "\n"},
            %{"value" => [@sentinel]},
            %{"value" => @sentinel, "extra" => @sentinel},
            %{}
          ] do
        conn =
          put(
            authorize(build_conn(), token),
            ~p"/rest/v1/floors/#{floor}/secrets/crm-token",
            JSON.encode!(attrs)
          )

        assert %{"value" => [_]} = json_response(conn, 422)["errors"]
        refute inspect(conn) =~ @sentinel
      end

      conn =
        put(conn, ~p"/rest/v1/floors/#{floor}/secrets/crm-token", ~s({"value":"#{@sentinel}",))

      assert %{"detail" => "Malformed request"} = json_response(conn, 400)["errors"]
      refute inspect(conn) =~ @sentinel
    end

    test "renders errors for a repeated value without the value", %{conn: conn, floor: floor} do
      body = ~s({"value":"#{@sentinel}","value":"second"})
      conn = put(conn, ~p"/rest/v1/floors/#{floor}/secrets/crm-token", body)
      assert %{"value" => [_]} = json_response(conn, 422)["errors"]
      refute inspect(conn) =~ @sentinel
    end

    test "accepts an encoded path without keeping the value", %{conn: conn, floor: floor} do
      conn =
        put(
          conn,
          "/rest/v1/floors/#{floor}/se%63rets/crm-token",
          JSON.encode!(%{"value" => @sentinel})
        )

      assert %{"name" => "crm-token"} = json_response(conn, 200)["data"]
      refute inspect(conn) =~ @sentinel
    end

    test "refuses an Admin before reading the value", %{floor: floor} do
      admin = user_token(user(:admin)).token

      conn =
        put(authorize(build_conn(), admin), ~p"/rest/v1/floors/#{floor}/secrets/crm-token", "{")

      assert json_response(conn, 403)
    end
  end

  describe "delete secret" do
    setup [:create_secret]

    test "deletes chosen secret", %{conn: conn, floor: floor} do
      conn = delete(conn, ~p"/rest/v1/floors/#{floor}/secrets/crm-token")
      assert %{"name" => "crm-token"} = json_response(conn, 200)["data"]

      assert_error_sent 404, fn ->
        delete(conn, ~p"/rest/v1/floors/#{floor}/secrets/crm-token")
      end
    end
  end

  defp create_floor(_), do: %{floor: floor_fixture().id}

  defp create_secret(%{scope: scope, floor: floor}) do
    {:ok, _} = Floors.set_secret(scope, floor, "crm-token", "Bearer first")
    :ok
  end
end
