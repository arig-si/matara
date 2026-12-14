defmodule MataraWeb.Floors.FloorLive.IndexTest do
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
    scope = Accounts.scope_for_user(owner)

    %{
      conn: log_in_user(conn, owner),
      owner: owner,
      scope: scope,
      projections: WorkProjections.start()
    }
  end

  test "lists Floors by name, each linking to its page", ctx do
    beta = floor(ctx.scope, "Beta")
    alpha = floor(ctx.scope, "Alpha")

    assert {:ok, view, _html} = live(ctx.conn, ~p"/dev/floors")
    assert names(view) == ["Alpha", "Beta"]

    assert Enum.map(rows(view), & &1["href"]) == [
             "/dev/floors/#{alpha.id}",
             "/dev/floors/#{beta.id}"
           ]

    assert Enum.map(rows(view), & &1["id"]) == [to_string(alpha.id), to_string(beta.id)]
  end

  test "shows the counts of a Floor", ctx do
    floor = floor(ctx.scope, "Release")
    station(ctx.scope, floor.default_revision_id, "build")
    station(ctx.scope, floor.default_revision_id, "review")
    submit(ctx.scope, floor, "Ship the notes")

    assert {:ok, view, _html} = live(ctx.conn, ~p"/dev/floors")

    assert [
             %{
               "name" => "Release",
               "defaultRevision" => 1,
               "revisions" => 1,
               "stations" => 2,
               "open" => 1,
               "needsYou" => 0,
               "lastSubmitted" => %{"label" => "Just now"}
             }
           ] = rows(view)
  end

  test "an Ask that waits for the user is counted beside the open Work Orders", ctx do
    floor = floor(ctx.scope, "Release")
    station(ctx.scope, floor.default_revision_id, "build")
    member = Accounts.scope_for_user(AcceptanceFixtures.user(:member))
    order = submit(member, floor, "Customer Ask")

    assert {:ok, %{token: token}} =
             Runtime.mint_runner_token(Scope.system(), order, %{"run" => 1})

    assert {:ok, runner} = CrossContext.authenticate_token(token)
    assert {:ok, _} = Work.post_ask(runner, order, %{"text" => "Which release?"})
    WorkProjections.settle(ctx.projections)

    assert {:ok, view, _html} = live(ctx.conn, ~p"/dev/floors")
    assert [%{"needsYou" => 1}] = rows(view)
  end

  test "a Floor without Work Orders shows no submission time", ctx do
    floor(ctx.scope, "Quiet")
    assert {:ok, view, _html} = live(ctx.conn, ~p"/dev/floors")
    assert [%{"open" => 0, "lastSubmitted" => nil}] = rows(view)
  end

  test "sends no rows when there are no Floors", ctx do
    assert {:ok, view, _html} = live(ctx.conn, ~p"/dev/floors")
    assert %{"floors" => [], "more" => false} = props(view)
  end

  test "loads more Floors", ctx do
    for n <- 1..51, do: floor(ctx.scope, "Floor #{String.pad_leading("#{n}", 2, "0")}")

    assert {:ok, view, _html} = live(ctx.conn, ~p"/dev/floors")
    assert length(names(view)) == 50
    refute "Floor 51" in names(view)
    assert props(view)["more"]

    render_hook(view, "more", %{})

    assert length(names(view)) == 51
    refute props(view)["more"]
  end

  test "updates when a Floor is created or a Work Order is submitted", ctx do
    assert {:ok, view, _html} = live(ctx.conn, ~p"/dev/floors")
    assert rows(view) == []

    floor = floor(ctx.scope, "Fresh")
    assert [%{"name" => "Fresh", "open" => 0}] = rows(view)

    station(ctx.scope, floor.default_revision_id, "build")
    submit(ctx.scope, floor, "A new delivery")
    WorkProjections.settle(ctx.projections)
    assert [%{"open" => 1}] = rows(view)
  end

  test "a visitor is sent to log in" do
    assert {:error, {:redirect, %{to: "/users/log-in"}}} = live(build_conn(), ~p"/dev/floors")
  end

  defp props(view), do: LiveSvelte.Test.get_svelte(view, name: "Floors").props

  defp rows(view), do: props(view)["floors"]

  defp names(view), do: Enum.map(rows(view), & &1["name"])

  defp floor(scope, name) do
    assert {:ok, floor} = CrossContext.create_floor(scope, %{"name" => name})
    floor
  end

  defp station(scope, revision_id, name) do
    assert {:ok, %{data: [group | _]}} = Revisions.list_groups(scope, revision_id, %{})

    assert {:ok, _} =
             ByID.create_station(scope, revision_id, %{
               "group_id" => group.id,
               "name" => name
             })
  end

  defp submit(scope, floor, title) do
    assert {:ok, work_order} =
             Work.submit_work_order(scope, %{
               "floor_id" => floor.id,
               "title" => title,
               "request" => "Deliver it",
               "budget_nano" => 40_000_000_000
             })

    to_string(Repo.get!(Views.WorkItem, work_order.root_work_item_id).id)
  end
end
