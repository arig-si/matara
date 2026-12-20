defmodule MataraWeb.Contracts.WorkerTest do
  use MataraWeb.ConnCase, async: true

  import Matara.AcceptanceFixtures

  @refused "Only the Worker of a Work Item can call this route."
  @routes [
    {:post, "/worker/v1/spend"},
    {:get, "/worker/v1/attachments/#{String.duplicate("0", 64)}"},
    {:post, "/worker/v1/mcp"}
  ]

  setup :register_and_authorize_runtime

  test "serves its OpenAPI document without a token" do
    %{"paths" => paths} = build_conn() |> get("/worker/v1/openapi.json") |> json_response(200)
    assert Enum.sort(Map.keys(paths)) == ["/worker/v1/attachments/{sha256}", "/worker/v1/spend"]
  end

  test "serves only a Worker's token", %{runtime: runtime} do
    {_owner, owner} = owner_fixture()

    for {method, path} <- @routes do
      for token <- [owner, runtime] do
        assert %{"errors" => %{"detail" => @refused}} =
                 token |> call(method, path) |> json_response(403)
      end

      assert "invalid" |> call(method, path) |> json_response(401)
    end
  end

  defp call(token, method, path) do
    build_conn()
    |> authorize(token)
    |> dispatch(@endpoint, method, path, "{}")
  end
end
