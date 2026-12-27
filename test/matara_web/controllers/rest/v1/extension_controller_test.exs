defmodule MataraWeb.Rest.V1.ExtensionControllerTest do
  use MataraWeb.ConnCase, async: true

  import OpenApiSpex.TestAssertions

  alias Matara.Extensions
  alias Matara.Extensions.Storage

  @identifier "com.example.tickets"
  @update_attrs %{"title" => "Tickets", "websocket_url" => "wss://tickets.example:4000/matara"}
  @invalid_attrs %{"title" => nil, "websocket_url" => nil}

  setup :register_and_authorize_owner

  describe "index" do
    setup [:create_extension]

    test "lists all extensions without their keys", %{conn: conn} do
      conn = get(conn, ~p"/rest/v1/extensions")

      assert [%{"identifier" => @identifier, "title" => "Tickets"} = extension] =
               json_response(conn, 200)["data"]

      refute Map.has_key?(extension, "key")
      assert_operation_response(conn, "list_extensions")
    end
  end

  describe "update extension" do
    test "renders extension with its key when data is valid", %{conn: conn} do
      conn = put(conn, ~p"/rest/v1/extensions/#{@identifier}", JSON.encode!(@update_attrs))

      assert %{
               "identifier" => @identifier,
               "title" => "Tickets",
               "short_name" => "tickets",
               "websocket_url" => "wss://tickets.example:4000/matara",
               "key" => _
             } =
               json_response(conn, 200)["data"]

      assert get_resp_header(conn, "cache-control") == ["no-store"]
      assert_operation_response(conn, "register_extension")
    end

    test "renders errors when data is invalid", %{conn: conn} do
      conn = put(conn, ~p"/rest/v1/extensions/#{@identifier}", JSON.encode!(@invalid_attrs))
      assert json_response(conn, 422)["errors"] != %{}
    end
  end

  describe "set extension enabled" do
    setup [:create_extension]

    test "renders the extension turned off, without a key", %{conn: conn} do
      conn = patch(conn, ~p"/rest/v1/extensions/#{@identifier}", JSON.encode!(%{enabled: false}))

      assert %{"enabled" => false, "websocket_url" => "wss://" <> _} =
               extension = json_response(conn, 200)["data"]

      refute Map.has_key?(extension, "key")
      assert_operation_response(conn, "set_extension_enabled")
    end

    test "renders errors when enabled is missing", %{conn: conn} do
      conn = patch(conn, ~p"/rest/v1/extensions/#{@identifier}", JSON.encode!(%{}))
      assert json_response(conn, 422)["errors"]["enabled"]
    end
  end

  describe "delete extension" do
    setup [:create_extension]

    test "deletes chosen extension", %{conn: conn} do
      conn = delete(conn, ~p"/rest/v1/extensions/#{@identifier}")
      assert %{"identifier" => @identifier} = json_response(conn, 200)["data"]

      assert_error_sent 404, fn -> delete(conn, ~p"/rest/v1/extensions/#{@identifier}") end
    end
  end

  describe "storage" do
    setup [:create_extension]

    test "lists every key, and no secret's value", %{conn: conn} do
      for {key, value, secret} <- [
            {"private_key", "do-not-show", true},
            {"app", %{"slug" => "matara2", "owner" => nil}, false},
            {"none", nil, false}
          ] do
        params = %{"key" => key, "value" => value, "secret" => secret}
        {:ok, _set} = Storage.handle_request(@identifier, "storage/set", params)
      end

      conn = get(conn, ~p"/rest/v1/extensions/#{@identifier}/storage")

      refute conn.resp_body =~ "do-not-show"

      assert [
               %{"key" => "app", "secret" => false, "value" => app, "updated_at" => _},
               %{"key" => "none", "secret" => false, "value" => nil} = none,
               %{"key" => "private_key", "secret" => true} = hidden
             ] = json_response(conn, 200)["data"]

      assert app == %{"slug" => "matara2", "owner" => nil}
      assert Map.has_key?(none, "value")
      refute Map.has_key?(hidden, "value")
      assert_operation_response(conn, "list_extension_storage")
    end

    test "renders 404 for an Extension that is not registered", %{conn: conn} do
      assert_error_sent 404, fn -> get(conn, ~p"/rest/v1/extensions/com.example.none/storage") end
    end

    test "is for the Owner only" do
      user = Matara.AcceptanceFixtures.user(:member)
      token = Matara.AcceptanceFixtures.user_token(user).token
      conn = authorize(Phoenix.ConnTest.build_conn(), token)

      assert json_response(get(conn, ~p"/rest/v1/extensions/#{@identifier}/storage"), 403)
    end
  end

  defp create_extension(%{scope: scope}) do
    {:ok, _} = Extensions.register(scope, @identifier, @update_attrs)
    :ok
  end
end
