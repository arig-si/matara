defmodule MataraWeb.Rest.ImageIncompatibleTest do
  use MataraWeb.ConnCase, async: true

  import Matara.AcceptanceFixtures
  import OpenApiSpex.TestAssertions

  alias Matara.CrossContext
  alias Matara.Work
  alias MataraWeb.WorkItemMcp.Reads

  @kind "image_incompatible"
  @held "held_image_incompatible"
  @reason "The Station image cannot execute /bin/sh."

  setup do
    subscribers = Matara.WorkSubscribers.start()
    {user, owner} = owner_fixture()
    runtime = runtime_fixture(user)
    %{"id" => floor} = resource(owner, :post, "/floors", %{"name" => "Image Floor"})
    [%{"id" => revision}] = resource(owner, :get, "/floors/#{floor}/revisions")
    [%{"id" => group}] = resource(owner, :get, "/revisions/#{revision}/groups")
    stations = "/revisions/#{revision}/stations"
    %{"id" => lead} = resource(owner, :post, stations, %{"name" => "lead", "group_id" => group})
    resource(owner, :post, stations, %{"name" => "build", "group_id" => group})
    resource(owner, :patch, "/groups/#{group}", %{"root_station_id" => lead})

    %{"id" => order, "root_item_id" => root} =
      resource(owner, :post, "/orders", %{
        "floor_id" => floor,
        "title" => "Image rejection",
        "request" => "Build the feature.",
        "budget_nano" => 1_000
      })

    lead_runner =
      runtime_resource(runtime, :post, "/items/#{root}/runner-token", %{"run" => 1})["token"]

    {:ok, customer} = CrossContext.authenticate_token(lead_runner)
    {:ok, _} = Work.act(customer, root, "commit", %{"understanding" => "Ready"})

    {:ok, %{id: child}} =
      Work.create_child(customer, root, %{
        "supplier" => "build",
        "title" => "Build",
        "request" => "Build the feature.",
        "budget_nano" => 100
      })

    child = to_string(child)

    %{
      subscribers: subscribers,
      user: user,
      owner: owner,
      runtime: runtime,
      customer: customer,
      floor: floor,
      order: order,
      child: child,
      item: "/items/#{child}",
      state_path: "/items/#{child}/run/state",
      report: %{"value" => @kind, "run" => 3, "reason" => "  " <> @reason <> " \n"}
    }
  end

  test "image rejection is Runtime-only and requires a positive run and a bounded reason", ctx do
    assert response(runtime_request(ctx.owner, :put, ctx.state_path, ctx.report), 403)

    runner =
      runtime_resource(ctx.runtime, :post, ctx.item <> "/runner-token", %{"run" => 1})["token"]

    assert response(runtime_request(runner, :put, ctx.state_path, ctx.report), 403)

    for {field, body} <- [
          {"run", Map.delete(ctx.report, "run")},
          {"run", %{ctx.report | "run" => 0}},
          {"run", %{ctx.report | "run" => "3"}},
          {"reason", Map.delete(ctx.report, "reason")},
          {"reason", %{ctx.report | "reason" => " \n"}},
          {"reason", %{ctx.report | "reason" => String.duplicate("é", 2_001)}},
          {"waiting_for", Map.put(ctx.report, "waiting_for", nil)},
          {"crashes", Map.put(ctx.report, "crashes", 0)}
        ] do
      assert %{"errors" => %{^field => [_]}} =
               ctx.runtime |> runtime_request(:put, ctx.state_path, body) |> json_response(422)
    end
  end

  test "image rejection immediately blocks the active launch and exact replay adds no history",
       ctx do
    runtime_resource(ctx.runtime, :put, ctx.state_path, %{
      "value" => "running",
      "run" => 3,
      "crashes" => 2
    })

    assert response(
             runtime_request(ctx.runtime, :put, ctx.state_path, %{ctx.report | "run" => 2}),
             409
           )

    conn = runtime_request(ctx.runtime, :put, ctx.state_path, ctx.report)
    assert %{"data" => receipt} = json_response(conn, 200)
    assert_operation_response(conn, "report_run_state")

    assert %{
             "state" => %{"value" => @kind, "run" => 3, "reason" => @reason, "crashes" => 2},
             "blocker" => %{"reason" => @kind, "detail" => @reason, "run" => 3}
           } = receipt

    assert %{
             "blockers" => [%{"reason" => @kind, "detail" => @reason}],
             "state" => "in_handoff"
           } = settled_item(ctx)

    assert Enum.any?(runtime_resource(ctx.runtime, :get, "/floors/#{ctx.floor}/runs"), fn run ->
             run["work_item_id"] == ctx.child and run["desired_state"]["reason"] == @held and
               run["desired_state"]["detail"] == @reason
           end)

    history_path = "/orders/#{ctx.order}/history"
    events = resource(ctx.owner, :get, history_path)

    assert Enum.any?(
             events,
             &(&1["kind"] == "blocker_raised" and &1["detail"]["reason"] == @kind and
                 &1["detail"]["detail"] == @reason)
           )

    assert runtime_resource(ctx.runtime, :put, ctx.state_path, %{ctx.report | "reason" => @reason}) ==
             receipt

    Matara.WorkSubscribers.settle(ctx.subscribers)
    assert resource(ctx.owner, :get, history_path) == events

    assert {:ok, inbox} = Reads.call("inbox", ctx.customer, %{})
    assert inbox =~ @reason
    assert inbox =~ "is blocked (image_incompatible)"

    assert {:ok, %{blockers: []}} =
             CrossContext.act_on_item(ctx.customer, ctx.child, "retry", %{})

    assert %{"blockers" => []} = settled_item(ctx)
    assert %{"desired_state" => %{"value" => "running", "run" => 4}} = run(ctx)

    assert response(runtime_request(ctx.runtime, :put, ctx.state_path, ctx.report), 409)

    new_reason = "The Station image has no Git on PATH."

    assert %{"blocker" => %{"reason" => @kind}, "state" => %{"run" => 4, "crashes" => 2}} =
             runtime_resource(ctx.runtime, :put, ctx.state_path, %{
               ctx.report
               | "run" => 4,
                 "reason" => new_reason
             })

    Matara.WorkSubscribers.settle(ctx.subscribers)
    assert {:ok, inbox} = Reads.call("inbox", ctx.customer, %{})
    assert inbox =~ new_reason

    {:ok, _} = CrossContext.act_on_item(ctx.customer, ctx.child, "cancel", %{})
    assert %{"state" => "cancelled"} = settled_item(ctx)
    assert %{"desired_state" => %{"value" => "stopped", "run" => 4}} = run(ctx)

    assert %{"state" => %{"value" => "stopped", "run" => 4, "crashes" => 2}} =
             runtime_resource(ctx.runtime, :put, ctx.state_path, %{
               "value" => "stopped",
               "run" => 4
             })
  end

  defp run(ctx) do
    Enum.find(
      runtime_resource(ctx.runtime, :get, "/floors/#{ctx.floor}/runs"),
      &(&1["work_item_id"] == ctx.child)
    )
  end

  defp settled_item(ctx) do
    Matara.WorkSubscribers.settle(ctx.subscribers)
    resource(ctx.owner, :get, ctx.item)
  end
end
