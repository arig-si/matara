defmodule Matara.Acceptance.ClearBlockerTest do
  use MataraWeb.ConnCase, async: false

  import Matara.AcceptanceFixtures,
    only: [owner_fixture: 0, request: 3, resource: 3, resource: 4]

  alias Matara.Access.Scope
  alias Matara.Accounts
  alias Matara.CrossContext
  alias Matara.EventStore
  alias Matara.Runtime
  alias Matara.Work
  alias Matara.Work.Projections
  alias Matara.WorkSubscribers

  setup do
    subscribers = WorkSubscribers.start()

    start_supervised!(
      EventStore.subscriber_spec(Projections.Blockers.projection(),
        callers: [self()],
        listen: false,
        poll_interval: :infinity
      )
    )

    {user, owner} = owner_fixture()
    %{"id" => floor} = resource(owner, :post, "/floors", %{"name" => "Blockers"})
    [%{"id" => revision}] = resource(owner, :get, "/floors/#{floor}/revisions")
    [%{"id" => group}] = resource(owner, :get, "/revisions/#{revision}/station-groups")

    resource(owner, :post, "/revisions/#{revision}/stations", %{
      "group_id" => group,
      "name" => "lead"
    })

    %{"root_work_item_id" => root} =
      resource(owner, :post, "/orders", %{
        "floor_id" => floor,
        "title" => "Release",
        "request" => "Prepare the release",
        "budget_nano" => 100
      })

    %{
      subscribers: subscribers,
      owner: owner,
      scope: Accounts.scope_for_user(user),
      root: root
    }
  end

  test "clearing a Blocker returns it cleared", ctx do
    id = to_string(Work.new_blocker_id())
    attrs = %{"id" => id, "reason" => "needs_access"}
    {:ok, _, _version} = Work.raise_blocker(worker_scope(ctx.root), ctx.root, attrs)

    conn = request(ctx.owner, :post, "/items/#{ctx.root}/blockers/#{id}/clear")
    assert %{"data" => %{"id" => ^id, "cleared_at" => cleared_at}} = json_response(conn, 200)
    assert cleared_at
  end

  test "retrying a blocked Work Item returns it without the Blocker", ctx do
    report = %{"value" => "image_incompatible", "run" => 1, "reason" => "no arm64"}
    {:ok, _} = Runtime.report_state(Scope.system(), ctx.root, report)
    WorkSubscribers.settle(ctx.subscribers)

    assert %{blockers: [_]} = Work.get_work_item!(ctx.scope, ctx.root)
    assert {:ok, %{blockers: []}} = CrossContext.act_on_item(ctx.scope, ctx.root, "retry", %{})
  end
end
