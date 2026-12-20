defmodule MataraWeb.RuntimeRunnerLaunchTest do
  use MataraWeb.ConnCase, async: true

  import Matara.AcceptanceFixtures
  import OpenApiSpex.TestAssertions

  alias Matara.Accounts
  alias Matara.ByID

  @refused "Only the Runner of a Work Item can call this route."

  @tag :tmp_dir
  test "a Runner reads what it launches with, and only its own", %{tmp_dir: tmp_dir} do
    {user, owner} = owner_fixture()
    scope = Accounts.scope_for_user(user)
    %{"id" => floor} = resource(owner, :post, "/floors", %{"name" => "Launch"})
    [%{"id" => revision}] = resource(owner, :get, "/floors/#{floor}/revisions")
    [%{"id" => group}] = resource(owner, :get, "/revisions/#{revision}/station-groups")
    path = Path.join(tmp_dir, "skill.tar.gz")

    :ok =
      :erl_tar.create(String.to_charlist(path), [{~c"SKILL.md", "# Skill\n"}], [:compressed])

    upload = %Plug.Upload{path: path, content_type: "application/gzip", filename: "skill.tar.gz"}
    {:ok, _} = ByID.put_skill(scope, revision, "assigned", upload)
    {:ok, _} = ByID.put_skill(scope, revision, "other", upload)
    stations = "/revisions/#{revision}/stations"

    %{"id" => lead} =
      resource(owner, :post, stations, %{
        "group_id" => group,
        "name" => "lead",
        "skills" => ["assigned"]
      })

    resource(owner, :post, stations, %{
      "group_id" => group,
      "name" => "peer",
      "skills" => ["other"]
    })

    resource(owner, :patch, "/station-groups/#{group}", %{"root_station_id" => lead})

    %{"root_work_item_id" => item} =
      resource(owner, :post, "/orders", %{
        "floor_id" => floor,
        "title" => "Launch",
        "request" => "Run the task.",
        "budget_nano" => 1_000
      })

    runtime = runtime_fixture(user)

    %{"token" => runner} =
      runtime_resource(runtime, :post, "/items/#{item}/runner-token", %{"run" => 1})

    setup = runtime_request(runner, :get, "/runner/setup")

    assert %{"data" => %{"station_id" => ^lead, "skills" => [%{"name" => "assigned"} = skill]}} =
             json_response(setup, 200)

    assert_operation_response(setup, "runner_setup")

    download = runtime_request(runner, :get, "/runner/skills/assigned")
    assert response(download, 200) == File.read!(path)
    assert get_resp_header(download, "content-type") == ["application/gzip"]
    assert get_resp_header(download, "etag") == [~s("#{skill["sha256"]}")]
    assert get_resp_header(download, "cache-control") == ["no-store"]

    for name <- ["other", "missing", "Invalid"] do
      assert response(runtime_request(runner, :get, "/runner/skills/#{name}"), 404)
    end

    member = user_token(user(:member)).token

    assert_error_sent 404, fn ->
      request(member, :get, "/revisions/#{revision}/skills/assigned")
    end

    assert request(runner, :get, "/revisions/#{revision}/skills/assigned").status == 403

    for token <- [owner, runtime] do
      assert %{"errors" => %{"detail" => @refused}} =
               token |> runtime_request(:get, "/runner/wake") |> json_response(403)
    end

    elsewhere = Ecto.UUID.generate()

    for forwarded <- ["mcp/crm", "extensions/com.example.tickets"] do
      conn =
        build_conn()
        |> put_req_header("authorization", "Bearer #{runner}")
        |> get("/work_items/#{elsewhere}/#{forwarded}")

      assert %{"errors" => %{"detail" => detail}} = json_response(conn, 403)
      assert detail == "Only the Runner of Work Item #{elsewhere} can call this route."

      conn =
        build_conn()
        |> put_req_header("authorization", "Bearer #{owner}")
        |> get("/work_items/#{item}/#{forwarded}")

      assert %{"errors" => %{"detail" => @refused}} = json_response(conn, 403)
    end
  end
end
