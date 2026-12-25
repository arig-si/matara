defmodule MataraWeb.Plugs.CanonicalHostTest do
  use MataraWeb.ConnCase, async: true

  setup %{conn: conn}, do: %{conn: %{conn | host: "127.0.0.1"}}

  test "sends a browser on 127.0.0.1 to Matara's own address", %{conn: conn} do
    for path <- ["/settings?a=b%20c", "/ext/com.example.clone/callback?code=1&state=2"] do
      assert redirected_to(get(conn, path)) == MataraWeb.Endpoint.url() <> path
      assert redirected_to(head(conn, path)) == MataraWeb.Endpoint.url() <> path
    end
  end

  test "leaves other requests alone", %{conn: conn} do
    assert conn |> get("/rest/v1/openapi.json") |> json_response(200)
    assert redirected_to(post(conn, "/ext/com.example.clone/callback")) == "/users/log-in"
    assert redirected_to(get(%{conn | host: "localhost"}, "/settings")) == "/users/log-in"
  end
end
