defmodule MataraWeb.Work.WorkOrderLive.IndexTest do
  use MataraWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Matara.AcceptanceFixtures
  alias Matara.Access.Scope
  alias Matara.Accounts
  alias Matara.ByID
  alias Matara.CrossContext
  alias Matara.Repo
  alias Matara.Revisions
  alias Matara.Runtime
  alias Matara.Work
  alias Matara.Work.Views
  alias Matara.WorkProjections

  setup %{conn: conn} do
    owner = AcceptanceFixtures.user(:owner)
    member = Accounts.scope_for_user(AcceptanceFixtures.user(:member))
    viewer = Accounts.scope_for_user(owner)
    assert {:ok, floor} = CrossContext.create_floor(viewer, %{"name" => "Release Floor"})
    revision = floor.default_revision_id
    assert {:ok, %{data: [group]}} = Revisions.list_groups(viewer, revision, %{})

    assert {:ok, _station} =
             ByID.create_station(viewer, revision, %{
               "group_id" => group.id,
               "name" => "build"
             })

    %{
      projections: WorkProjections.start(),
      conn: log_in_user(conn, owner),
      viewer: viewer,
      member: member,
      floor: floor
    }
  end

  test "orders sections before slicing and refreshes the same loaded depth", ctx do
    cancelled = submit(ctx, ctx.viewer, "Cancelled delivery")
    other_customer = submit(ctx, ctx.member, "Another customer's return")
    open = for n <- 1..48, do: submit(ctx, ctx.viewer, "Open delivery #{n}")
    ask = submit(ctx, ctx.member, "Customer Ask")

    review = submit(ctx, ctx.viewer, "Your returned delivery")

    assert {:ok, _} = Work.act(ctx.viewer, cancelled.root_item_id, "cancel", %{})

    assert {:ok, _} =
             Work.post_ask(runner(ask), ask.root_item_id, %{
               "text" => "Which release?"
             })

    return_order(other_customer, runner(other_customer))
    return_order(review, runner(review))

    open_titles =
      Enum.map(
        Enum.sort_by(open, &{-DateTime.to_unix(&1.created_at, :microsecond), &1.id}),
        & &1.title
      )

    WorkProjections.settle(ctx.projections)
    assert {:ok, view, _html} = live(ctx.conn, ~p"/dev/orders")
    assert titles(view) == [ask.title, review.title] ++ open_titles
    refute Enum.any?(rows(view), &(&1["section"] == "ended"))
    assert props(view)["more"]

    render_hook(view, "more", %{})

    assert titles(view) ==
             [ask.title, review.title] ++
               open_titles ++ [other_customer.title, cancelled.title]

    assert {:ok, _} = Work.act(ctx.viewer, review.root_item_id, "accept", %{})
    WorkProjections.settle(ctx.projections)

    assert titles(view) ==
             [ask.title] ++
               open_titles ++ [other_customer.title, review.title, cancelled.title]

    refute props(view)["more"]
  end

  test "a waiting ApprovalRequest moves a shown order under Needs you, live", ctx do
    waiting = submit(ctx, ctx.viewer, "Delivery awaiting approval")
    plain = submit(ctx, ctx.viewer, "Plain delivery")

    assert {:ok, view, _html} = live(ctx.conn, ~p"/dev/orders")
    assert titles(view) == [plain.title, waiting.title]

    runner(waiting)
    raise_approval(waiting)

    assert titles(view) == [waiting.title, plain.title]
    assert [%{"section" => "needs-you", "approvalCount" => 1, "askCount" => 0}, _] = rows(view)
  end

  test "sends each order what the view shows, linking to its page", ctx do
    order = submit(ctx, ctx.viewer, "Ship the release notes")

    assert {:ok, view, _html} = live(ctx.conn, ~p"/dev/orders")

    assert [row] = rows(view)
    assert row["id"] == order.id
    assert row["href"] == "/dev/orders/#{order.id}"
    assert row["floorName"] == ctx.floor.name
    assert row["state"] == "in_handoff"
    assert row["section"] == "other-open"
    assert %{"label" => "Just now", "exact" => _, "datetime" => _} = row["created"]
    assert row["ended"] == nil
    assert {row["spent"], row["budget"]} == {"$0.00", "$40.00"}
  end

  test "an order on a deleted Floor still shows its Floor", ctx do
    submit(ctx, ctx.viewer, "Ship from a deleted Floor")
    assert {:ok, _} = ByID.mark_floor_deleted(ctx.viewer, ctx.floor.id)
    WorkProjections.settle(ctx.projections)

    assert {:ok, view, _html} = live(ctx.conn, ~p"/dev/orders")
    assert [%{"floorName" => name}] = rows(view)
    assert name == ctx.floor.name
  end

  test "sends no rows when there are no Work Orders", ctx do
    assert {:ok, view, _html} = live(ctx.conn, ~p"/dev/orders")
    assert %{"orders" => [], "more" => false} = props(view)
  end

  test "a visitor is sent to log in" do
    assert {:error, {:redirect, %{to: "/users/log-in"}}} = live(build_conn(), ~p"/dev/orders")
  end

  defp props(view), do: LiveSvelte.Test.get_svelte(view, name: "Orders").props

  defp rows(view), do: props(view)["orders"]

  defp titles(view), do: Enum.map(rows(view), & &1["title"])

  defp submit(ctx, scope, title, attrs \\ %{}) do
    assert {:ok, work_order} =
             Work.submit_work_order(
               scope,
               Map.merge(
                 %{
                   "floor_id" => ctx.floor.id,
                   "title" => title,
                   "request" => "Deliver it",
                   "budget_nano" => 40_000_000_000
                 },
                 attrs
               )
             )

    root = Repo.get!(Views.WorkItem, work_order.root_work_item_id)

    %{
      id: to_string(work_order.id),
      root_item_id: to_string(root.id),
      title: root.title,
      created_at: root.created_at
    }
  end

  defp runner(%{root_item_id: root}) do
    assert {:ok, %{token: token}} =
             Runtime.mint_runner_token(Scope.system(), root, %{"run" => 1})

    assert {:ok, scope} = CrossContext.authenticate_token(token)
    scope
  end

  defp raise_approval(%{root_item_id: item}) do
    assert {:ok, :created, _} =
             Runtime.raise_approval_request(Scope.system(), item, %{
               "run" => 1,
               "request_id" => Ecto.UUID.generate(),
               "tool_name" => "record",
               "title" => "Record a label",
               "arguments" => [],
               "offered_actions" => ["reject", "allow_once"]
             })
  end

  defp return_order(%{root_item_id: root}, runner) do
    assert {:ok, _} = Work.act(runner, root, "commit", %{"understanding" => "Ready"})
    assert {:ok, _} = Work.act(runner, root, "return", %{"result" => "Delivered"})
  end
end
