defmodule MataraWeb.OrdersLiveTest do
  use MataraWeb.ConnCase, async: true

  import Phoenix.LiveViewTest

  alias Matara.{
    AcceptanceFixtures,
    Accounts,
    CrossContext,
    Floors,
    Repo,
    Revisions,
    WorkProjections
  }

  alias Matara.Work.{Evented, Views}

  setup %{conn: conn} do
    owner = AcceptanceFixtures.person(:owner)
    member = Accounts.scope_for_user(AcceptanceFixtures.person(:member))
    viewer = Accounts.scope_for_user(owner)
    assert {:ok, floor} = CrossContext.create_floor(viewer, %{"name" => "Release Floor"})
    revision = floor.default_revision_id
    assert {:ok, %{data: [group]}} = Revisions.list_groups(viewer, revision, %{})

    assert {:ok, _station} =
             Revisions.create_station(viewer, revision, %{
               "group_id" => group.id,
               "name" => "build"
             })

    assert {:ok, %{token: token}} = Accounts.issue_runtime_token(owner.email)
    assert {:ok, runtime} = CrossContext.authenticate_token(token)

    %{
      projections: WorkProjections.start(),
      conn: log_in_user(conn, owner),
      viewer: viewer,
      member: member,
      floor: floor,
      runtime: runtime
    }
  end

  test "orders sections before slicing and refreshes the same loaded depth", ctx do
    cancelled = submit(ctx, ctx.viewer, "Cancelled delivery")
    other_customer = submit(ctx, ctx.member, "Another customer's return")
    open = for n <- 1..48, do: submit(ctx, ctx.viewer, "Open delivery #{n}")
    ask = submit(ctx, ctx.member, "Customer Ask")

    review = submit(ctx, ctx.viewer, "Your returned delivery")

    assert {:ok, _} = Evented.act(ctx.viewer, cancelled.root_item_id, "cancel", %{})

    assert {:ok, _} =
             Evented.post_ask(runner(ctx, ask), ask.root_item_id, %{
               "text" => "Which release?"
             })

    return_order(other_customer, runner(ctx, other_customer))
    return_order(review, runner(ctx, review))

    open_titles =
      Enum.map(
        Enum.sort_by(open, &{-DateTime.to_unix(&1.created_at, :microsecond), &1.id}),
        & &1.title
      )

    WorkProjections.settle(ctx.projections)
    assert {:ok, view, html} = live(ctx.conn, ~p"/orders")
    assert titles(html) == [ask.title, review.title] ++ open_titles
    refute has_element?(view, "#orders-ended")

    assert titles(render_click(element(view, "button", "Load more Work Orders"))) ==
             [ask.title, review.title] ++
               open_titles ++ [other_customer.title, cancelled.title]

    assert {:ok, _} = Evented.act(ctx.viewer, review.root_item_id, "accept", %{})
    WorkProjections.settle(ctx.projections)

    assert titles(render(view)) ==
             [ask.title] ++
               open_titles ++ [other_customer.title, review.title, cancelled.title]

    refute has_element?(view, "button", "Load more Work Orders")
  end

  test "a waiting ApprovalRequest the viewer may answer puts the order under Needs you", ctx do
    waiting = submit(ctx, ctx.viewer, "Delivery awaiting approval")
    plain = submit(ctx, ctx.viewer, "Plain delivery")

    assert {:ok, view, html} = live(ctx.conn, ~p"/orders")
    assert titles(html) == [plain.title, waiting.title]

    raise_approval(runner(ctx, waiting), waiting)

    html = render(view)
    assert titles(html) == [waiting.title, plain.title]
    assert has_element?(view, "#orders td div", "Needs you · 1 approval waiting")
  end

  test "links to the detail using the title and omits the visible order ID", ctx do
    order = submit(ctx, ctx.viewer, "Ship the release notes")
    assert {:ok, _view, html} = live(ctx.conn, ~p"/orders")
    document = LazyHTML.from_document(html)
    links = LazyHTML.query(document, ~s(#orders a[href="/orders/#{order.id}"]))
    assert Enum.map(links, &LazyHTML.text/1) == [order.title]
    refute LazyHTML.text(LazyHTML.query(document, "#orders")) =~ order.id
  end

  test "an order on a deleted Floor still shows its Floor", ctx do
    order = submit(ctx, ctx.viewer, "Ship from a deleted Floor")
    assert {:ok, _} = Floors.mark_floor_deleted(ctx.viewer, ctx.floor.id)
    WorkProjections.settle(ctx.projections)

    assert {:ok, view, _html} = live(ctx.conn, ~p"/orders")
    assert has_element?(view, "#orders td.orders-floor", ctx.floor.name)

    assert {:ok, view, _html} = live(ctx.conn, ~p"/orders/#{order.id}")
    assert has_element?(view, "#work-order-summary a", ctx.floor.name)
  end

  defp titles(html) do
    html
    |> LazyHTML.from_document()
    |> LazyHTML.query("#orders tr a")
    |> Enum.map(&LazyHTML.text/1)
  end

  defp submit(ctx, scope, title, attrs \\ %{}) do
    assert {:ok, work_order} =
             Evented.submit_work_order(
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

  defp runner(ctx, %{root_item_id: root}) do
    assert {:ok, %{token: token}} =
             Evented.mint_runner_token(ctx.runtime, root, %{"run" => 1})

    assert {:ok, scope} = CrossContext.authenticate_token(token)
    scope
  end

  defp raise_approval(runner, %{root_item_id: item}) do
    session = Ecto.UUID.generate()
    assert {:ok, %{epoch: epoch}} = Evented.get_approval_claim(runner, item)

    assert {:ok, _} =
             Evented.claim_approvals(runner, item, %{
               "runner_session_id" => session,
               "expected_epoch" => epoch
             })

    assert {:ok, :created, _} =
             Evented.raise_approval_request(runner, item, %{
               "runner_session_id" => session,
               "request_id" => Ecto.UUID.generate(),
               "tool_name" => "record",
               "title" => "Record a label",
               "arguments" => [],
               "offered_actions" => ["reject", "allow_once"]
             })
  end

  defp return_order(%{root_item_id: root}, runner) do
    assert {:ok, _} = Evented.act(runner, root, "commit", %{"understanding" => "Ready"})
    assert {:ok, _} = Evented.act(runner, root, "return", %{"result" => "Delivered"})
  end
end
