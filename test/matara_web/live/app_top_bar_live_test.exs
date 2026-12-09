defmodule MataraWeb.AppTopBarLiveTest do
  use MataraWeb.ConnCase, async: true

  import Phoenix.LiveViewTest

  alias Matara.{AcceptanceFixtures, Accounts, CrossContext, Revisions, WorkProjections}
  alias Matara.Work

  setup %{conn: conn} do
    owner = AcceptanceFixtures.person(:owner)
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
      floor: floor,
      runtime: runtime
    }
  end

  test "a signed-in person sees the pages, the account menu and the theme switch", ctx do
    {:ok, view, _html} = live(ctx.conn, ~p"/floors")

    bar = find_live_child(view, "app-top-bar")
    assert has_element?(bar, "a[href='/orders']", "Work Orders")
    assert has_element?(bar, "a[href='/floors'][aria-current=page]", "Floors")
    refute has_element?(bar, "a[href='/orders'][aria-current=page]")
    assert has_element?(bar, "#site-account")
    assert has_element?(bar, "#site-theme")
    refute has_element?(bar, "a", "Log in")
  end

  test "the Work Orders page is the marked page on /orders", ctx do
    {:ok, view, _html} = live(ctx.conn, ~p"/orders")

    bar = find_live_child(view, "app-top-bar")
    assert has_element?(bar, "a[href='/orders'][aria-current=page]")
    refute has_element?(bar, "a[href='/floors'][aria-current=page]")
  end

  test "the count follows the Work Orders that need the person, live", ctx do
    {:ok, view, _html} = live(ctx.conn, ~p"/floors")
    bar = find_live_child(view, "app-top-bar")
    refute has_element?(bar, "[aria-label^='Needs you']")

    order = submit(ctx, "Delivery awaiting approval")
    raise_approval(runner(ctx, order), order)

    assert render(bar) =~ ~s(aria-label="Needs you: 1")
  end

  test "the count shows on a page that does not load Work Orders", ctx do
    order = submit(ctx, "Delivery awaiting approval")
    raise_approval(runner(ctx, order), order)

    {:ok, view, html} = live(ctx.conn, ~p"/users/settings")

    assert html =~ ~s(aria-label="Needs you: 1")
    assert has_element?(find_live_child(view, "app-top-bar"), "[aria-label='Needs you: 1']")
  end

  test "a logged-out visitor sees the brand, the theme switch and the log in link", %{conn: _} do
    {:ok, view, html} = live(build_conn(), ~p"/")

    bar = find_live_child(view, "app-top-bar")
    assert has_element?(bar, "a.site-brand", "Matara")
    assert has_element?(bar, "#site-theme")
    assert has_element?(bar, "a[href='/users/log-in']", "Log in")
    refute has_element?(bar, "#site-account")
    refute has_element?(bar, "a[href='/orders']")
    refute html =~ "Needs you:"
  end

  defp submit(ctx, title) do
    assert {:ok, order} =
             Work.submit_work_order(ctx.viewer, %{
               "floor_id" => ctx.floor.id,
               "title" => title,
               "request" => "Deliver it",
               "budget_nano" => 40_000_000_000
             })

    %{root_item_id: to_string(order.root_work_item_id)}
  end

  defp runner(ctx, %{root_item_id: root}) do
    assert {:ok, %{token: token}} = Work.mint_runner_token(ctx.runtime, root, %{"run" => 1})
    assert {:ok, scope} = CrossContext.authenticate_token(token)
    scope
  end

  defp raise_approval(runner, %{root_item_id: item}) do
    session = Ecto.UUID.generate()
    assert {:ok, %{epoch: epoch}} = Work.get_approval_claim(runner, item)

    assert {:ok, _} =
             Work.claim_approvals(runner, item, %{
               "runner_session_id" => session,
               "expected_epoch" => epoch
             })

    assert {:ok, :created, _} =
             Work.raise_approval_request(runner, item, %{
               "runner_session_id" => session,
               "request_id" => Ecto.UUID.generate(),
               "tool_name" => "record",
               "title" => "Record a label",
               "arguments" => [],
               "offered_actions" => ["reject", "allow_once"]
             })
  end
end
