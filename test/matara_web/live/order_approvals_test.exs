defmodule MataraWeb.OrderApprovalsTest do
  use MataraWeb.ConnCase, async: false

  import Matara.AcceptanceFixtures

  alias Matara.CrossContext
  alias Matara.Runtime
  alias Matara.WorkSubscribers

  setup do
    subscribers = WorkSubscribers.start()
    {owner, user} = owner_fixture()
    runtime = runtime_fixture(owner)
    %{"id" => floor} = resource(user, :post, "/floors", %{"name" => "Approval Floor"})
    [%{"id" => revision}] = resource(user, :get, "/floors/#{floor}/revisions")
    [%{"id" => group}] = resource(user, :get, "/revisions/#{revision}/station-groups")

    %{"id" => station} =
      resource(user, :post, "/revisions/#{revision}/stations", %{
        "group_id" => group,
        "name" => "build"
      })

    resource(user, :patch, "/station-groups/#{group}", %{"root_station_id" => station})

    %{"id" => order, "root_work_item_id" => item_id} =
      resource(user, :post, "/orders", %{
        "floor_id" => floor,
        "title" => "Build the feature",
        "request" => "Prepare the feature.",
        "budget_nano" => 100
      })

    item = "/items/#{item_id}"

    %{"token" => runner} =
      runtime_resource(runtime, :post, item <> "/runner-token", %{"run" => 1})

    runtime_resource(runtime, :put, item <> "/run/state", %{"value" => "running", "run" => 1})
    WorkSubscribers.settle(subscribers)

    %{
      subscribers: subscribers,
      owner: owner,
      user: user,
      runtime: runtime,
      order: order,
      item: item,
      item_id: item_id,
      runner: runner
    }
  end

  test "an unsupported permission appears in live history without waiting for a user",
       ctx do
    request_id = Ecto.UUID.generate()
    path = "/runner/approval-diagnostics/" <> request_id
    tool_name = "fixture_<record>"
    body = %{"run" => 1, "tool_name" => tool_name}

    assert response(runtime_request("invalid", :put, path, body), 401)
    assert response(runtime_request(ctx.user, :put, path, body), 403)

    assert %{"errors" => %{"request_id" => [_]}} =
             ctx.runner
             |> runtime_request(:put, "/runner/approval-diagnostics/invalid", body)
             |> json_response(422)

    assert %{"errors" => %{"tool_name" => [_]}} =
             ctx.runner
             |> runtime_request(:put, path, Map.delete(body, "tool_name"))
             |> json_response(422)

    assert response(runtime_request(ctx.runner, :put, path, body), 204) == ""

    assert resource(ctx.user, :get, "/approval-requests?work_order_id=#{ctx.order}") == []
    assert %{"approval_waiting" => false} = resource(ctx.user, :get, ctx.item)
    {:ok, runner_scope} = CrossContext.authenticate_token(ctx.runner)
    assert Runtime.approval_revision(runner_scope, ctx.item_id) == {:ok, 0}

    assert [%{"work_item_id" => item_id, "detail" => %{"tool_name" => ^tool_name}}] =
             resource(
               ctx.user,
               :get,
               "/orders/#{ctx.order}/history?kind=approval_untranslatable"
             )

    assert item_id == ctx.item_id

    runtime_resource(ctx.runtime, :put, ctx.item <> "/run/state", %{
      "value" => "running",
      "run" => 2
    })

    assert %{"errors" => %{"detail" => "Approval run ended"}} =
             ctx.runner |> runtime_request(:put, path, body) |> json_response(409)
  end

  test "raise requires reject and at least one supported allow", ctx do
    path = "/runner/approval-requests"

    body = %{
      "run" => 1,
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
               |> runtime_request(:post, path, Map.put(body, "offered_actions", actions))
               |> json_response(422)
    end

    assert resource(ctx.user, :get, "/approval-requests?work_order_id=#{ctx.order}") == []

    assert %{"offered_actions" => ["reject", "allow_for_work_item"]} =
             runtime_resource(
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
