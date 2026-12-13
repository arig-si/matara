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

    assert props(view) == %{"section" => "floors", "needsYou" => 0, "email" => nil}
  end

  test "shows the account, and ignores a section it does not know", ctx do
    {:ok, view, _html} = top_bar(ctx.conn, "elsewhere")

    assert %{"section" => nil, "needsYou" => 0, "email" => email} = props(view)
    assert email == ctx.viewer.user.email
  end

  test "the count follows the Work Orders that need the user, live", ctx do
    {:ok, view, _html} = top_bar(ctx.conn, "floors")

    order = submit(ctx, "Delivery awaiting approval")
    runner(order)
    raise_approval(order)

    assert props(view)["needsYou"] == 1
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
