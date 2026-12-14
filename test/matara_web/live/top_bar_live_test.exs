defmodule MataraWeb.TopBarLiveTest do
  use MataraWeb.ConnCase, async: true

  import Phoenix.LiveViewTest

  alias Matara.AcceptanceFixtures
  alias Matara.Access.Scope
  alias Matara.Accounts
  alias Matara.ByID
  alias Matara.CrossContext
  alias Matara.Revisions
  alias Matara.Runtime
  alias Matara.Work
  alias Matara.WorkProjections
  alias MataraWeb.TopBarLive

  setup %{conn: conn} do
    owner = AcceptanceFixtures.user(:owner)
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
      floor: floor
    }
  end

  defp props(view), do: LiveSvelte.Test.get_svelte(view, name: "AppTopBar").props

  defp top_bar(conn, section),
    do: live_isolated(conn, TopBarLive, session: %{"section" => section})

  test "a visitor has no account and nothing needing them" do
    {:ok, view, _html} = top_bar(build_conn(), "floors")

    assert props(view) == %{
             "links" => [],
             "email" => nil,
             "homeHref" => "/dev/home",
             "settingsHref" => "/dev/users/settings",
             "logInHref" => "/dev/users/log-in",
             "logOutAction" => "/users/log-out"
           }
  end

  test "marks the current section among the links beside the account", ctx do
    {:ok, view, _html} = top_bar(ctx.conn, "floors")

    assert %{"links" => [orders, floors], "email" => email} = props(view)
    assert %{"label" => "Work Orders", "href" => "/dev/orders", "current" => false} = orders

    assert %{"label" => "Floors", "href" => "/dev/floors", "current" => true, "count" => 0} =
             floors

    assert email == ctx.viewer.user.email
  end

  test "marks no section for a page outside them", ctx do
    {:ok, view, _html} = top_bar(ctx.conn, "")

    refute Enum.any?(props(view)["links"], & &1["current"])
  end

  test "the count follows the Work Orders that need the user, live", ctx do
    {:ok, view, _html} = top_bar(ctx.conn, "floors")

    order = submit(ctx, "Delivery awaiting approval")
    runner(order)
    raise_approval(order)

    assert [%{"count" => 1}, %{"count" => 0}] = props(view)["links"]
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

  defp runner(%{root_item_id: root}) do
    assert {:ok, %{token: token}} = Runtime.mint_runner_token(Scope.system(), root, %{"run" => 1})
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
end
