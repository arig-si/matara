defmodule MataraWeb.Contracts.RuntimeTest do
  use MataraWeb.ConnCase, async: true

  import Ecto.Query
  import Matara.AcceptanceFixtures

  alias Matara.CrossContext
  alias Matara.Repo
  alias Matara.Work
  alias Matara.Work.Views.WorkItem

  @refused "Only a Runtime Implementation can call this route."
  @runner_refused "Only the Runner of a Work Item can call this route."

  setup :register_and_authorize_runtime

  test "serves its OpenAPI document without a token" do
    document = build_conn() |> get("/runtime/v1/openapi.json") |> json_response(200)
    assert %{"info" => %{"title" => "Matara Runtime API"}} = document
    assert Enum.all?(Map.keys(document["paths"]), &String.starts_with?(&1, "/runtime/v1/"))
  end

  test "serves the Runtime's routes only to a runtime token", %{scope: scope, runtime: runtime} do
    {_owner, owner} = owner_fixture()
    runner = runner_token_fixture(runtime, work_order_fixture(scope).root_item_id)
    id = Ecto.UUID.generate()

    for {method, path} <- [
          {:get, "/floors"},
          {:get, "/floors/#{id}/runs"},
          {:get, "/stations/#{id}"},
          {:get, "/revisions/#{id}"},
          {:post, "/items/#{id}/runner-token"},
          {:put, "/items/#{id}/run/state"}
        ] do
      for token <- [owner, runner] do
        assert %{"errors" => %{"detail" => @refused}} =
                 token |> runtime_request(method, path) |> json_response(403)
      end

      assert "invalid" |> runtime_request(method, path) |> json_response(401)
    end
  end

  test "serves the Runner's routes only to a runner token", %{runtime: runtime} do
    {_owner, owner} = owner_fixture()
    id = Ecto.UUID.generate()

    for {method, path} <- [
          {:get, "/runner/work-item"},
          {:get, "/runner/station"},
          {:get, "/runner/stations"},
          {:get, "/runner/revision"},
          {:get, "/runner/floor"},
          {:get, "/runner/setup"},
          {:get, "/runner/skills/review"},
          {:put, "/runner/heartbeat"},
          {:put, "/runner/parked"},
          {:put, "/runner/session"},
          {:post, "/runner/transcript"},
          {:post, "/runner/approval-requests"},
          {:get, "/runner/approval-requests/#{id}"},
          {:put, "/runner/approval-requests/#{id}/close"},
          {:put, "/runner/approval-diagnostics/#{id}"}
        ],
        token <- [owner, runtime] do
      assert %{"errors" => %{"detail" => @runner_refused}} =
               token |> runtime_request(method, path) |> json_response(403)

      assert "invalid" |> runtime_request(method, path) |> json_response(401)
    end
  end

  describe "a runner token" do
    setup :authorize_runner

    test "is refused once its Work Item ended over an hour ago", ctx do
      %{scope: scope, item: item, runner: runner} = ctx
      {:ok, _} = CrossContext.act_on_item(scope, item, "cancel", %{"reason" => "Late"})

      assert runner |> runtime_request(:put, "/runner/parked") |> response(204)

      {:ok, id} = Work.parse_work_item_id(item)
      ended_at = DateTime.shift(DateTime.utc_now(), hour: -1, second: -1)
      {1, _} = Repo.update_all(where(WorkItem, id: ^id), set: [ended_at: ended_at])

      assert runner |> runtime_request(:put, "/runner/parked") |> json_response(401)
    end

    test "gets a bad request in the REST error shape", %{runner: runner} do
      conn = authorize(build_conn(), runner)

      for path <- ["/runtime/v1/runner/transcript", "/runtime/v1/runner/approval-requests"] do
        assert %{"errors" => %{"detail" => "Malformed request"}} =
                 conn |> post(path, "{") |> json_response(400)

        assert %{"errors" => %{"request" => ["requires a JSON object"]}} =
                 conn |> post(path, "") |> json_response(422)
      end
    end
  end

  test "answers a bad request in the REST error shape", %{conn: conn} do
    path = "/runtime/v1/items/#{Ecto.UUID.generate()}/runner-token"

    assert %{"errors" => %{"detail" => "Malformed request"}} =
             conn |> post(path, "{") |> json_response(400)

    assert %{"errors" => %{"request" => ["requires a JSON object"]}} =
             conn |> post(path, "") |> json_response(422)

    assert %{"errors" => %{"detail" => "Malformed request"}} =
             conn |> get("/runtime/v1/floors?after=%FF") |> json_response(400)
  end
end
