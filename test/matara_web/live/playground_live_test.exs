defmodule MataraWeb.PlaygroundLiveTest do
  use MataraWeb.ConnCase, async: true

  import Phoenix.LiveViewTest

  defp props(view, name \\ "Playground"), do: LiveSvelte.Test.get_svelte(view, name: name).props

  test "completing and cancelling update the work orders the component receives", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/dev/playground")

    render_hook(view, "complete", %{"id" => "WO-1042"})
    render_hook(view, "cancel", %{"id" => "WO-1043"})

    assert %{"events" => ["cancel WO-1043", "complete WO-1042"], "workOrders" => orders} =
             props(view)

    assert %{"WO-1042" => "done", "WO-1043" => "cancelled"} =
             Map.new(orders, &{&1["id"], &1["status"]})
  end

  test "the form shows the changeset's errors and never echoes the password", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/dev/playground?tab=plumbing")

    assert %{"errors" => %{"email" => [], "password" => []}} = props(view)["plumbing"]["form"]

    render_hook(view, "validate_pond", %{"pond" => %{"email" => "quack", "password" => "short"}})

    assert %{"form" => form, "submitNow" => false} = props(view)["plumbing"]
    assert form["values"] == %{"email" => "quack", "password" => ""}
    assert form["errors"]["email"] == ["must have the @ sign and no spaces"]
    assert form["errors"]["password"] == ["should be at least 12 character(s)"]
  end

  test "a valid submit tells the page to post the form", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/dev/playground?tab=plumbing")

    render_hook(view, "submit_pond", %{
      "pond" => %{"email" => "duck@pond.example", "password" => "quack-quack-quack"}
    })

    assert props(view)["plumbing"]["submitNow"]
  end

  test "a flash reaches the notices component", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/dev/playground?tab=plumbing")

    render_hook(view, "flash", %{"kind" => "error"})

    assert props(view, "PageNotices")["flash"] == %{"error" => "The pond is closed."}
  end

  test "the URL drives the drawer", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/dev/playground?tab=plumbing&item=reeds")

    assert %{"name" => "Plant reeds", "notesHtml" => html} = props(view)["plumbing"]["selected"]
    assert html =~ "<strong>north</strong>"

    render_patch(view, "/dev/playground?tab=plumbing")

    assert props(view)["plumbing"]["selected"] == nil
  end

  test "posting the form and deleting flash and return to the playground", %{conn: conn} do
    conn = post(conn, "/dev/playground/submissions", %{pond: %{email: "duck@pond.example"}})

    assert redirected_to(conn) == "/dev/playground?tab=plumbing"
    assert Phoenix.Flash.get(conn.assigns.flash, :info) == "Saved duck@pond.example."

    conn = delete(build_conn(), "/dev/playground/submissions")

    assert Phoenix.Flash.get(conn.assigns.flash, :info) == "Deleted."
  end
end
