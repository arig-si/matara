defmodule Matara.Acceptance.ClearBlockerTest do
  use MataraWeb.ConnCase, async: true

  import Matara.AcceptanceFixtures,
    only: [owner_fixture: 0, request: 3, resource: 3, resource: 4]

  alias Matara.Accounts
  alias Matara.CrossContext
  alias Matara.Work
  alias Matara.WorkSubscribers

  setup do
    subscribers = WorkSubscribers.all()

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
    id = blocker_fixture(ctx.root)

    conn = request(ctx.owner, :post, "/items/#{ctx.root}/blockers/#{id}/clear")
    assert %{"data" => %{"id" => ^id, "cleared_at" => cleared_at}} = json_response(conn, 200)
    assert cleared_at
  end

  test "retrying a blocked Work Item returns it without the Blocker", ctx do
    blocker_fixture(ctx.root)
    WorkSubscribers.run(ctx.subscribers)

    assert %{blockers: [_]} = Work.get_work_item!(ctx.scope, ctx.root)
    assert {:ok, %{blockers: []}} = CrossContext.act_on_item(ctx.scope, ctx.root, "retry", %{})
  end
end
