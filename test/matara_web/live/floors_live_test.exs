defmodule MataraWeb.FloorsLiveTest do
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

  alias Matara.Work
  alias Matara.Work.Views

  setup %{conn: conn} do
    owner = AcceptanceFixtures.person(:owner)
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

    assert {:ok, view, html} = live(ctx.conn, ~p"/floors")
    assert names(html) == ["Alpha", "Beta"]
    assert has_element?(view, ~s(#floors a[href="/floors/#{alpha.id}"]), "Alpha")
    assert has_element?(view, ~s(#floors a[href="/floors/#{beta.id}"]), "Beta")
    refute has_element?(view, "#floors-panel", alpha.id)

    headers = view |> render() |> LazyHTML.from_document() |> LazyHTML.query("#floors-panel th")

    assert Enum.map(headers, &(&1 |> LazyHTML.text() |> String.trim())) ==
             [
               "Floor",
               "Default Revision",
               "Revisions",
               "Stations",
               "Open Work Orders",
               "Last Work Order"
             ]
  end

  test "shows the counts of a Floor", ctx do
    floor = floor(ctx.scope, "Release")
    station(ctx.scope, floor.default_revision_id, "build")
    station(ctx.scope, floor.default_revision_id, "review")
    submit(ctx.scope, floor, "Ship the notes")

    assert {:ok, view, _html} = live(ctx.conn, ~p"/floors")
    cells = row_cells(view, floor)

    assert Enum.take(cells, 5) == ["Release", "1", "1", "2", "1"]
    assert List.last(cells) =~ ~r/^Just now/
    refute has_element?(view, "#floors-#{floor.id}", "need you")
  end

  test "an Ask that waits for the person is counted beside the open Work Orders", ctx do
    floor = floor(ctx.scope, "Release")
    station(ctx.scope, floor.default_revision_id, "build")
    member = Accounts.scope_for_user(AcceptanceFixtures.person(:member))
    order = submit(member, floor, "Customer Ask")
    assert {:ok, %{token: token}} = Accounts.issue_runtime_token(ctx.owner.email)
    assert {:ok, runtime} = CrossContext.authenticate_token(token)
    assert {:ok, %{token: token}} = Work.mint_runner_token(runtime, order, %{"run" => 1})
    assert {:ok, runner} = CrossContext.authenticate_token(token)
    assert {:ok, _} = Work.post_ask(runner, order, %{"text" => "Which release?"})
    WorkProjections.settle(ctx.projections)

    assert {:ok, view, _html} = live(ctx.conn, ~p"/floors")
    assert has_element?(view, "#floors-#{floor.id}", "1 need you")
  end

  test "a Floor without Work Orders shows no submission time", ctx do
    floor = floor(ctx.scope, "Quiet")
    assert {:ok, view, _html} = live(ctx.conn, ~p"/floors")
    assert row_cells(view, floor) |> Enum.drop(4) == ["0", ""]
  end

  test "shows an empty state when there are no Floors", ctx do
    assert {:ok, view, _html} = live(ctx.conn, ~p"/floors")
    assert has_element?(view, "#floors-panel h2", "No Floors yet")
    refute has_element?(view, "#floors")
    refute has_element?(view, "button", "Load more Floors")
  end

  test "loads more Floors", ctx do
    for n <- 1..51, do: floor(ctx.scope, "Floor #{String.pad_leading("#{n}", 2, "0")}")

    assert {:ok, view, html} = live(ctx.conn, ~p"/floors")
    assert length(names(html)) == 50
    refute "Floor 51" in names(html)

    html = render_click(element(view, "button", "Load more Floors"))
    assert length(names(html)) == 51
    refute has_element?(view, "button", "Load more Floors")
  end

  test "updates when a Floor is created or a Work Order is submitted", ctx do
    assert {:ok, view, _html} = live(ctx.conn, ~p"/floors")
    refute has_element?(view, "#floors")

    floor = floor(ctx.scope, "Fresh")
    assert has_element?(view, "#floors-#{floor.id}", "Fresh")
    assert row_cells(view, floor) |> Enum.at(4) == "0"

    station(ctx.scope, floor.default_revision_id, "build")
    submit(ctx.scope, floor, "A new delivery")
    assert row_cells(view, floor) |> Enum.at(4) == "1"
  end

  test "the Floor page shows the name and the default Revision", ctx do
    floor = floor(ctx.scope, "Release Floor")

    assert {:ok, view, _html} = live(ctx.conn, ~p"/floors/#{floor.id}")
    assert has_element?(view, "h1", "Release Floor")
    assert has_element?(view, "#floor-default-revision", "Default Revision 1")
  end

  test "the Floor page answers not found for an unknown or deleted Floor", ctx do
    assert_error_sent 404, fn -> get(ctx.conn, ~p"/floors/#{Ecto.UUID.generate()}") end
    assert_error_sent 404, fn -> get(ctx.conn, ~p"/floors/not-a-floor") end

    floor = floor(ctx.scope, "Gone")
    assert {:ok, _} = Floors.mark_floor_deleted(ctx.scope, floor.id)
    assert_error_sent 404, fn -> get(ctx.conn, ~p"/floors/#{floor.id}") end
  end

  defp names(html) do
    html
    |> LazyHTML.from_document()
    |> LazyHTML.query("#floors tr a")
    |> Enum.map(&(&1 |> LazyHTML.text() |> String.trim()))
  end

  defp row_cells(view, floor) do
    view
    |> render()
    |> LazyHTML.from_document()
    |> LazyHTML.query("#floors-#{floor.id} td")
    |> Enum.map(&(&1 |> LazyHTML.text() |> String.split() |> Enum.join(" ")))
  end

  defp floor(scope, name) do
    assert {:ok, floor} = CrossContext.create_floor(scope, %{"name" => name})
    floor
  end

  defp station(scope, revision_id, name) do
    assert {:ok, %{data: [group | _]}} = Revisions.list_groups(scope, revision_id, %{})

    assert {:ok, _} =
             Revisions.create_station(scope, revision_id, %{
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
