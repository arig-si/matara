defmodule MataraWeb.ScopeRefreshTest do
  use MataraWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Matara.{AcceptanceFixtures, Accounts, CrossContext, Repo, Revisions, WorkProjections}
  alias Matara.Work.Evented

  test "an open LiveView sends a removed person to log in on the next event", %{conn: conn} do
    person = AcceptanceFixtures.person(:member)
    {:ok, view, _html} = live(log_in_user(conn, person), ~p"/orders")

    Repo.delete!(person)

    assert {:error, {:redirect, %{to: "/users/log-in"}}} = render_click(view, "more", %{})
  end

  test "an open LiveView sends a removed person to log in on the next message", %{conn: conn} do
    person = AcceptanceFixtures.person(:member)
    {:ok, view, _html} = live(log_in_user(conn, person), ~p"/orders")

    Repo.delete!(person)
    send(view.pid, :work_orders_changed)

    assert_redirect(view, "/users/log-in")
  end

  test "an open LiveView handles the next event with a lowered role", %{conn: conn} do
    owner = AcceptanceFixtures.person(:owner)
    scope = Accounts.scope_for_user(owner)
    projections = WorkProjections.start()
    {:ok, floor} = CrossContext.create_floor(scope, %{"name" => "Release Floor"})
    {:ok, %{data: [group]}} = Revisions.list_groups(scope, floor.default_revision_id, %{})

    {:ok, _station} =
      Revisions.create_station(scope, floor.default_revision_id, %{
        "group_id" => group.id,
        "name" => "build"
      })

    {:ok, order} =
      Evented.submit_work_order(scope, %{
        "floor_id" => floor.id,
        "title" => "Publish the release",
        "request" => "Ship the release package",
        "budget_nano" => 100
      })

    WorkProjections.settle(projections)
    {:ok, view, _html} = live(log_in_user(conn, owner), ~p"/orders/#{order.id}")
    assert has_element?(view, "#root-work-actions")

    owner |> Ecto.Changeset.change(role: :viewer) |> Repo.update!()
    render_click(view, "more", %{"collection" => "history"})

    refute has_element?(view, "#root-work-actions")
  end
end
