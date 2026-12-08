defmodule MataraWeb.Rest.ImageIncompatibleTest do
  use MataraWeb.ConnCase, async: true

  import Matara.AcceptanceFixtures
  import OpenApiSpex.TestAssertions
  import Phoenix.LiveViewTest

  alias MataraWeb.WorkItemMcp.Reads

  @kind "image_incompatible"
  @held "held_image_incompatible"
  @reason "The Station image cannot execute /bin/sh."

  setup do
    projections = Matara.WorkProjections.start()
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

    lead_runner = resource(runtime, :post, "/items/#{root}/runner-token", %{"run" => 1})["token"]
    resource(lead_runner, :post, "/items/#{root}/actions/commit", %{"understanding" => "Ready"})

    %{"id" => child} =
      resource(lead_runner, :post, "/items/#{root}/children", %{
        "supplier" => "build",
        "title" => "Build",
        "request" => "Build the feature.",
        "budget_nano" => 100
      })

    {:ok, customer} = Matara.CrossContext.authenticate_token(lead_runner)

    %{
      projections: projections,
      user: user,
      owner: owner,
      runtime: runtime,
      lead_runner: lead_runner,
      customer: customer,
      floor: floor,
      order: order,
      child: child,
      item: "/items/#{child}",
      actual: "/items/#{child}/actual",
      report: %{"value" => @kind, "run" => 3, "reason" => "  " <> @reason <> " \n"}
    }
  end

  test "image rejection is Runtime-only and requires a positive run and a bounded reason", ctx do
    assert response(request(ctx.owner, :put, ctx.actual, ctx.report), 403)

    runner = resource(ctx.runtime, :post, ctx.item <> "/runner-token", %{"run" => 1})["token"]
    assert response(request(runner, :put, ctx.actual, ctx.report), 403)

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
               ctx.runtime |> request(:put, ctx.actual, body) |> json_response(422)
    end
  end

  test "image rejection immediately holds the active launch and exact replay adds no history",
       ctx do
    resource(ctx.runtime, :put, ctx.actual, %{"value" => "running", "run" => 3, "crashes" => 2})

    assert response(request(ctx.runtime, :put, ctx.actual, %{ctx.report | "run" => 2}), 409)

    conn = request(ctx.runtime, :put, ctx.actual, ctx.report)
    assert %{"data" => receipt} = json_response(conn, 200)
    assert_operation_response(conn, "report_actual")

    assert %{
             "actual" => %{"value" => @kind, "run" => 3, "reason" => @reason, "crashes" => 2},
             "held_kind" => @kind
           } = receipt

    assert %{
             "wanted" => %{"value" => "idle", "reason" => @held, "detail" => @reason},
             "held_kind" => @kind,
             "held_detail" => @reason,
             "state" => "in_handoff"
           } = settled_item(ctx)

    assert Enum.any?(resource(ctx.runtime, :get, "/floors/#{ctx.floor}/runs"), fn run ->
             run["work_item_id"] == ctx.child and run["wanted"]["reason"] == @held
           end)

    history_path = "/orders/#{ctx.order}/history"
    events = resource(ctx.owner, :get, history_path)

    assert Enum.any?(
             events,
             &(&1["kind"] == "held" and &1["detail"]["reason"] == @kind and
                 &1["detail"]["detail"] == @reason)
           )

    assert resource(ctx.runtime, :put, ctx.actual, %{ctx.report | "reason" => @reason}) == receipt
    Matara.WorkProjections.settle(ctx.projections)
    assert resource(ctx.owner, :get, history_path) == events

    assert {:ok, inbox} = Reads.call("inbox", ctx.customer, %{})
    assert inbox =~ @reason
    assert inbox =~ "rejected the Station image"

    assert {:ok, _, html} = live(log_in_user(ctx.conn, ctx.user), ~p"/orders/#{ctx.order}")
    assert html =~ @reason

    for value <- ~w(running waiting crashed stopped) do
      body = %{"value" => value, "run" => 3}
      body = if value == "waiting", do: Map.put(body, "waiting_for", "work"), else: body
      assert response(request(ctx.runtime, :put, ctx.actual, body), 409)
    end

    assert response(request(ctx.runtime, :put, ctx.actual, %{ctx.report | "run" => 4}), 409)

    assert response(
             request(ctx.runtime, :put, ctx.actual, %{
               ctx.report
               | "reason" => "Different failure."
             }),
             409
           )

    assert %{"held_kind" => nil} = resource(ctx.lead_runner, :post, ctx.item <> "/actions/retry")

    assert %{"held_kind" => nil, "wanted" => %{"value" => "running", "run" => 4}} =
             settled_item(ctx)

    assert response(request(ctx.runtime, :put, ctx.actual, ctx.report), 409)

    new_reason = "The Station image has no Git on PATH."

    assert %{"held_kind" => @kind, "actual" => %{"run" => 4, "crashes" => 2}} =
             resource(ctx.runtime, :put, ctx.actual, %{
               ctx.report
               | "run" => 4,
                 "reason" => new_reason
             })

    Matara.WorkProjections.settle(ctx.projections)
    assert {:ok, inbox} = Reads.call("inbox", ctx.customer, %{})
    assert inbox =~ new_reason

    resource(ctx.lead_runner, :post, ctx.item <> "/actions/cancel")
    assert %{"wanted" => %{"value" => "stopped", "run" => 4}} = settled_item(ctx)

    assert response(request(ctx.runtime, :put, ctx.actual, %{ctx.report | "run" => 5}), 409)

    assert %{"actual" => %{"value" => "stopped", "run" => 4, "crashes" => 2}} =
             resource(ctx.runtime, :put, ctx.actual, %{"value" => "stopped", "run" => 4})
  end

  test "amending clears the image hold and fences a rejection from before the edit", ctx do
    runner = resource(ctx.runtime, :post, ctx.item <> "/runner-token", %{"run" => 1})["token"]
    resource(runner, :post, ctx.item <> "/actions/commit", %{"understanding" => "Ready"})

    assert %{"held_kind" => @kind, "actual" => %{"run" => 3, "crashes" => 0}} =
             resource(ctx.runtime, :put, ctx.actual, ctx.report)

    resource(ctx.lead_runner, :post, ctx.item <> "/actions/amend", %{"reply" => "Try again."})

    assert %{"held_kind" => nil, "wanted" => %{"value" => "running", "run" => 4}} =
             settled_item(ctx)

    assert response(request(ctx.runtime, :put, ctx.actual, ctx.report), 409)

    assert %{"held_kind" => nil, "actual" => %{"value" => "running", "run" => 4}} =
             resource(ctx.runtime, :put, ctx.actual, %{"value" => "running", "run" => 4})
  end

  defp settled_item(ctx) do
    Matara.WorkProjections.settle(ctx.projections)
    resource(ctx.owner, :get, ctx.item)
  end
end
