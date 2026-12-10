defmodule MataraWeb.OrderApprovalsTest do
  use MataraWeb.ConnCase, async: false

  import Matara.AcceptanceFixtures

  alias Matara.{CrossContext, WorkProjections}
  alias Matara.Work

  setup do
    projections = WorkProjections.start()
    {owner, person} = owner_fixture()
    runtime = runtime_fixture(owner)
    %{"id" => floor} = resource(person, :post, "/floors", %{"name" => "Approval Floor"})
    [%{"id" => revision}] = resource(person, :get, "/floors/#{floor}/revisions")
    [%{"id" => group}] = resource(person, :get, "/revisions/#{revision}/groups")

    %{"id" => station} =
      resource(person, :post, "/revisions/#{revision}/stations", %{
        "group_id" => group,
        "name" => "build"
      })

    resource(person, :patch, "/groups/#{group}", %{"root_station_id" => station})

    %{"id" => order, "root_item_id" => item_id} =
      resource(person, :post, "/orders", %{
        "floor_id" => floor,
        "title" => "Build the feature",
        "request" => "Prepare the feature.",
        "budget_nano" => 100
      })

    item = "/items/#{item_id}"
    %{"token" => runner} = resource(runtime, :post, item <> "/runner-token", %{"run" => 1})
    resource(runtime, :put, item <> "/actual", %{"value" => "running", "run" => 1})
    WorkProjections.settle(projections)

    %{
      projections: projections,
      owner: owner,
      person: person,
      runtime: runtime,
      order: order,
      item: item,
      item_id: item_id,
      runner: runner
    }
  end

  test "an unsupported permission appears in live history without waiting for a person",
       ctx do
    request_id = Ecto.UUID.generate()
    path = ctx.item <> "/approval-diagnostics/" <> request_id
    tool_name = "fixture_<record>"
    body = %{"tool_name" => tool_name}

    assert response(request("invalid", :put, path, body), 401)
    assert response(request(ctx.person, :put, path, body), 403)

    assert %{"errors" => %{"request_id" => [_]}} =
             ctx.runner
             |> request(:put, ctx.item <> "/approval-diagnostics/invalid", body)
             |> json_response(422)

    assert %{"errors" => %{"tool_name" => [_]}} =
             ctx.runner
             |> request(:put, path, Map.delete(body, "tool_name"))
             |> json_response(422)

    assert response(request(ctx.runner, :put, path, body), 204) == ""

    assert resource(ctx.person, :get, "/approval-requests?work_order_id=#{ctx.order}") == []
    assert %{"approval_waiting" => false} = resource(ctx.person, :get, ctx.item)
    {:ok, runner_scope} = CrossContext.authenticate_token(ctx.runner)
    assert Work.approval_revision(runner_scope, ctx.item_id) == {:ok, 0}

    assert [%{"work_item_id" => item_id, "detail" => %{"tool_name" => ^tool_name}}] =
             resource(
               ctx.person,
               :get,
               "/orders/#{ctx.order}/history?kind=approval_untranslatable"
             )

    assert item_id == ctx.item_id

    resource(ctx.runtime, :put, ctx.item <> "/actual", %{"value" => "running", "run" => 2})

    assert %{"errors" => %{"detail" => "Approval run ended"}} =
             ctx.runner |> request(:put, path, body) |> json_response(409)
  end

  test "raise requires reject and at least one supported allow", ctx do
    path = ctx.item <> "/approval-requests"

    body = %{
      "request_id" => Ecto.UUID.generate(),
      "tool_name" => "fixture_record",
      "title" => "Record a sample"
    }

    for actions <- [
          ["reject"],
          ["allow_once", "allow_for_work_item"],
          ["reject", "native_allow"],
          ["reject", "allow_once", "allow_once"]
        ] do
      assert %{"errors" => %{"offered_actions" => [_]}} =
               ctx.runner
               |> request(:post, path, Map.put(body, "offered_actions", actions))
               |> json_response(422)
    end

    assert resource(ctx.person, :get, "/approval-requests?work_order_id=#{ctx.order}") == []

    assert %{"offered_actions" => ["reject", "allow_for_work_item"]} =
             resource(
               ctx.runner,
               :post,
               path,
               Map.put(body, "offered_actions", [
                 "allow_for_work_item",
                 "reject"
               ])
             )
  end
end
