defmodule MataraWeb.RuntimeApi.V1.RunControllerTest do
  use MataraWeb.ConnCase, async: true

  import Matara.AcceptanceFixtures
  import OpenApiSpex.TestAssertions

  alias Matara.ByID
  alias Matara.CrossContext
  alias Matara.Repo
  alias Matara.Revisions
  alias Matara.Runtime
  alias Matara.Work
  alias Matara.Work.Views.WorkItem
  alias Matara.WorkSubscribers

  @state_attrs %{"value" => "running", "run" => 1}
  @profile %{
    "name" => "codex",
    "harness" => "codex",
    "model" => "example",
    "when" => "By default",
    "recommended" => true
  }

  setup :register_and_authorize_runtime

  describe "index" do
    test "lists the runs of a floor", %{conn: conn, scope: scope} do
      subscribers = WorkSubscribers.start()
      floor = floor_fixture()
      runtime = %{"docker" => %{"image" => "example.com/runner:1"}}

      {:ok, _} =
        ByID.update_revision(scope, floor.default_revision_id, %{"runtime" => runtime})

      {:ok, work_order, _version} = Work.submit_work_order(scope, order_attrs(floor))

      item = to_string(work_order.root_work_item_id)
      WorkSubscribers.settle(subscribers)

      conn = get(conn, ~p"/runtime/v1/floors/#{floor.id}/runs")

      assert %{
               "data" => [
                 %{
                   "work_item_id" => ^item,
                   "station_name" => "lead",
                   "image" => "example.com/runner:1",
                   "desired_state" => %{"run" => 0},
                   "state" => nil
                 }
               ],
               "next_after" => nil
             } = json_response(conn, 200)

      assert_operation_response(conn, "list_runs")
    end

    test "renders errors for a Station with stored unsupported settings", ctx do
      %{conn: conn, scope: scope} = ctx
      subscribers = WorkSubscribers.start()
      floor = floor_fixture()
      {:ok, %{data: [station]}} = Revisions.list_stations(scope, floor.default_revision_id, %{})
      {:ok, _} = ByID.update_station(scope, station.id, %{"profiles" => [@profile]})
      {:ok, _, _version} = Work.submit_work_order(scope, order_attrs(floor))
      unsupported_settings_fixture(station.id)
      WorkSubscribers.settle(subscribers)

      conn = get(conn, ~p"/runtime/v1/floors/#{floor.id}/runs")
      assert %{"harness_settings" => [_]} = json_response(conn, 422)["errors"]
    end
  end

  describe "mint token" do
    setup [:create_work_item]

    test "renders token when data is valid", %{conn: conn, item: item} do
      conn = post(conn, ~p"/runtime/v1/items/#{item}/runner-token", JSON.encode!(%{"run" => 1}))
      assert %{"token" => _} = json_response(conn, 201)["data"]
      assert_operation_response(conn, "mint_runner_token")
      assert Repo.get!(WorkItem, item).worker == "runner:#{item}"
    end

    test "renders errors when data is invalid", %{runtime: runtime, item: item} do
      for attrs <- [%{}, %{"run" => 0}, %{"run" => "1"}] do
        conn = authorize(build_conn(), runtime)
        conn = post(conn, ~p"/runtime/v1/items/#{item}/runner-token", JSON.encode!(attrs))
        assert %{"run" => [_]} = json_response(conn, 422)["errors"]
      end
    end

    test "renders conflict for a cancelled Work Item", ctx do
      %{conn: conn, scope: scope, runtime: runtime, item: item} = ctx
      runner_token_fixture(runtime, item)
      {:ok, _} = CrossContext.act_on_item(scope, item, "cancel", %{"reason" => "Late"})

      conn = post(conn, ~p"/runtime/v1/items/#{item}/runner-token", JSON.encode!(%{"run" => 2}))
      assert json_response(conn, 409)
      assert %{run: 1} = Runtime.current_run(item)
    end

    test "revokes the previous runner token", %{conn: conn, runtime: runtime, item: item} do
      previous = runner_token_fixture(runtime, item)

      conn = post(conn, ~p"/runtime/v1/items/#{item}/runner-token", JSON.encode!(%{"run" => 1}))
      assert json_response(conn, 201)
      Oban.drain_queue(queue: :default, with_safety: false)

      conn = put(authorize(build_conn(), previous), ~p"/runtime/v1/runner/parked", "{}")
      assert json_response(conn, 401)
    end
  end

  describe "report state" do
    setup [:create_work_item]

    test "renders state when data is valid", %{conn: conn, runtime: runtime, item: item} do
      runner_token_fixture(runtime, item)

      conn = put(conn, ~p"/runtime/v1/items/#{item}/run/state", JSON.encode!(@state_attrs))
      assert %{"state" => %{"run" => 1}} = json_response(conn, 200)["data"]
      assert_operation_response(conn, "report_run_state")
    end
  end

  defp create_work_item(%{scope: scope}) do
    %{item: work_order_fixture(scope).root_item_id}
  end

  defp order_attrs(floor) do
    %{
      "floor_id" => floor.id,
      "title" => "Launch",
      "request" => "Run the task.",
      "budget_nano" => 1_000
    }
  end
end
