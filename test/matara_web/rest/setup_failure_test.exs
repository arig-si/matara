defmodule MataraWeb.Rest.SetupFailureTest do
  use MataraWeb.ConnCase, async: false

  import Matara.AcceptanceFixtures
  import OpenApiSpex.TestAssertions

  alias Matara.CrossContext
  alias Matara.Repo
  alias Matara.Runtime.Views.CurrentRun
  alias Matara.Work
  alias Matara.WorkSubscribers
  alias MataraWeb.WorkItemMcp.Reads

  @script "printf setup-script-marker"
  @tail "setup-output-marker <script>\nlast line"
  @reason "Station setup failed (exit status 7)."

  setup do
    subscribers = WorkSubscribers.start()
    {user, owner} = owner_fixture()
    runtime = runtime_fixture(user)
    %{"id" => floor} = resource(owner, :post, "/floors", %{"name" => "Setup Floor"})
    [%{"id" => revision}] = resource(owner, :get, "/floors/#{floor}/revisions")
    [%{"id" => group}] = resource(owner, :get, "/revisions/#{revision}/groups")
    path = "/revisions/#{revision}/stations"
    %{"id" => lead} = resource(owner, :post, path, %{"name" => "lead", "group_id" => group})

    %{"id" => station} =
      resource(owner, :post, path, %{"name" => "build", "group_id" => group, "setup" => @script})

    resource(owner, :patch, "/groups/#{group}", %{"root_station_id" => lead})

    %{"id" => order, "root_item_id" => root} =
      resource(owner, :post, "/orders", %{
        "floor_id" => floor,
        "title" => "Setup failure",
        "request" => "Prepare the feature.",
        "budget_nano" => 1_000
      })

    lead_runner =
      runtime_resource(runtime, :post, "/items/#{root}/runner-token", %{"run" => 1})["token"]

    {:ok, lead_scope} = CrossContext.authenticate_token(lead_runner)
    {:ok, _} = Work.act(lead_scope, root, "commit", %{"understanding" => "Ready"})

    {:ok, %{id: child}} =
      Work.create_child(lead_scope, root, %{
        "supplier" => "build",
        "title" => "Configure",
        "request" => "Prepare the feature.",
        "budget_nano" => 100
      })

    child = to_string(child)

    item = "/items/#{child}"
    runner = runtime_resource(runtime, :post, item <> "/runner-token", %{"run" => 1})["token"]

    %{
      subscribers: subscribers,
      user: user,
      owner: owner,
      runtime: runtime,
      station: station,
      order: order,
      root: root,
      lead_runner: lead_runner,
      child: child,
      item: item,
      runner: runner
    }
  end

  test "only the Runner of the Work Item reads the Station script", context do
    %{child: child, station: station, runner: runner, lead_runner: lead_runner} = context

    assert %{"station" => %{"id" => ^station, "setup" => @script}} =
             runtime_resource(runner, :get, "/runner/work-item")

    {:ok, supplier_scope} = CrossContext.authenticate_token(runner)
    assert {:ok, view} = Work.fetch_worker_view(supplier_scope, child)
    refute Map.has_key?(view.station, :setup)

    for tool <- ["work_item", "stations"] do
      assert {:ok, text} = Reads.call(tool, supplier_scope, %{})
      refute text =~ @script
    end

    refute JSON.encode!(runtime_resource(lead_runner, :get, "/runner/work-item")) =~ @script
  end

  test "a setup give-up tail stays private to Work Order viewers and clears with the Blocker",
       context do
    %{
      subscribers: subscribers,
      owner: owner,
      runtime: runtime,
      order: order,
      lead_runner: lead_runner,
      child: child,
      item: item,
      runner: runner
    } = context

    runtime_resource(runtime, :put, item <> "/run/state", %{"value" => "running", "run" => 1})
    report_path = "/runner/session"
    report = %{"status" => "gave_up", "run" => 1, "reason" => @reason, "setup_output" => @tail}

    assert response(runtime_request(runner, :put, report_path, %{report | "run" => 0}), 409)

    for bad <- [nil, 7, String.duplicate("é", 2_001)] do
      assert %{"errors" => %{"setup_output" => [_]}} =
               runner
               |> runtime_request(:put, report_path, %{report | "setup_output" => bad})
               |> json_response(422)
    end

    for body <- [
          %{"status" => "working", "run" => 1, "setup_output" => @tail},
          %{"status" => "waiting", "waiting_for" => "approval", "run" => 1, "setup_output" => ""}
        ] do
      assert %{"errors" => %{"setup_output" => [_]}} =
               runner |> runtime_request(:put, report_path, body) |> json_response(422)
    end

    WorkSubscribers.settle(subscribers)
    watch_session_telemetry()

    assert %{"blocker" => %{"reason" => "gave_up"}} =
             receipt = runtime_resource(runner, :put, report_path, report)

    WorkSubscribers.settle(subscribers)

    assert %{"blockers" => [%{"reason" => "gave_up", "detail" => @reason}]} =
             resource(owner, :get, item)

    refute Map.has_key?(receipt, "setup_output")
    refute JSON.encode!(receipt) =~ "setup-output-marker"
    assert_received {:router_params, :start, start_body, start_params}
    assert_received {:router_params, :stop, stop_body, stop_params}

    for params <- [start_body, start_params, stop_body, stop_params] do
      refute Map.has_key?(params, "setup_output")
    end

    ciphertext = Repo.get!(CurrentRun, child).setup_output_ciphertext
    assert is_binary(ciphertext)
    refute ciphertext =~ "setup-output-marker"
    assert runtime_resource(runner, :put, report_path, report) == receipt

    viewer = :viewer |> user() |> user_token() |> Map.fetch!(:token)
    assert %{"setup_output" => @tail} = resource(viewer, :get, item)

    assert Enum.any?(resource(viewer, :get, "/orders/#{order}/items"), fn row ->
             row["id"] == child and row["setup_output"] == @tail
           end)

    WorkSubscribers.settle(subscribers)
    events = resource(owner, :get, "/orders/#{order}/history")
    spec = MataraWeb.Rest.ApiSpec.spec()
    Enum.each(events, &assert_schema(&1, "Event", spec))
    refute JSON.encode!(events) =~ "setup-output-marker"
    assert response(request(viewer, :get, item <> "/transcript"), 200) == ""
    {:ok, customer_scope} = CrossContext.authenticate_token(lead_runner)
    assert {:ok, inbox} = Reads.call("inbox", customer_scope, %{})
    assert inbox =~ @reason
    refute inbox =~ "setup-output-marker"

    runtime_resource(runner, :put, report_path, Map.delete(report, "setup_output"))
    assert %{"setup_output" => nil} = resource(owner, :get, item)

    runtime_resource(runner, :put, report_path, %{report | "setup_output" => ""})
    assert %{"setup_output" => ""} = resource(owner, :get, item)
    {:ok, lead_scope} = CrossContext.authenticate_token(lead_runner)
    {:ok, _} = CrossContext.act_on_item(lead_scope, child, "retry", %{})
    WorkSubscribers.settle(subscribers)

    assert response(
             runtime_request(runner, :put, report_path, %{report | "setup_output" => ""}),
             409
           )

    assert %{
             "setup_output" => nil,
             "blockers" => [],
             "run" => %{"number" => 2, "state" => %{"run" => 1}, "session" => %{"run" => 1}}
           } = resource(owner, :get, item)
  end

  test "a setup output that cannot be decrypted reads as nil",
       %{owner: owner, runtime: runtime, runner: runner, child: child, item: item} do
    runtime_resource(runtime, :put, item <> "/run/state", %{"value" => "running", "run" => 1})
    report = %{"status" => "gave_up", "run" => 1, "reason" => @reason, "setup_output" => @tail}
    runtime_resource(runner, :put, "/runner/session", report)
    assert %{"setup_output" => @tail} = resource(owner, :get, item)

    ciphertext = Phoenix.Token.encrypt(MataraWeb.Endpoint, "work item setup output", @tail)

    CurrentRun
    |> Repo.get!(child)
    |> Ecto.Changeset.change(setup_output_ciphertext: ciphertext)
    |> Repo.update!()

    assert %{"setup_output" => nil} = resource(owner, :get, item)
  end

  test "order lists and detail say the root is blocked without replacing its lifecycle state",
       ctx do
    path = "/orders/#{ctx.order}"
    assert %{"state" => "in_work", "blocked" => false} = resource(ctx.owner, :get, path)
    assert [%{"state" => "in_work", "blocked" => false}] = resource(ctx.owner, :get, "/orders")

    runtime_resource(ctx.lead_runner, :put, "/runner/session", %{
      "status" => "gave_up",
      "run" => 1,
      "reason" => @reason
    })

    WorkSubscribers.settle(ctx.subscribers)
    detail = request(ctx.owner, :get, path)
    assert_operation_response(detail, "get_order")

    assert %{"data" => %{"state" => "in_work", "blocked" => true}} =
             json_response(detail, 200)

    list = request(ctx.owner, :get, "/orders")
    assert_operation_response(list, "list_orders")

    assert %{"data" => [%{"state" => "in_work", "blocked" => true}]} =
             json_response(list, 200)
  end

  defp watch_session_telemetry do
    id = {__MODULE__, self()}
    events = for phase <- [:start, :stop], do: [:phoenix, :router_dispatch, phase]

    :ok = :telemetry.attach_many(id, events, &__MODULE__.receive_params/4, self())
    on_exit(fn -> :telemetry.detach(id) end)
  end

  def receive_params([:phoenix, :router_dispatch, phase], _, %{conn: conn}, test) do
    if conn.path_info == ["runtime", "v1", "runner", "session"] do
      send(test, {:router_params, phase, conn.body_params, conn.params})
    end
  end
end
