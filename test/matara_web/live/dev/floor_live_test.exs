defmodule MataraWeb.Dev.FloorLiveTest do
  use MataraWeb.ConnCase, async: false

  import Matara.WorkOrderPageFixtures
  import Phoenix.LiveViewTest

  alias Matara.AcceptanceFixtures
  alias Matara.ByID
  alias Matara.CrossContext
  alias Matara.Floors
  alias Matara.Revisions

  setup %{conn: conn} do
    ctx = floor_with_stations()
    Map.put(ctx, :conn, log_in_user(conn, ctx.owner))
  end

  test "shows the name, the default Revision and the counts", ctx do
    submit(ctx)
    settle(ctx)
    view = open(ctx)

    assert %{
             "name" => "Page Floor",
             "defaultRevision" => 1,
             "revision" => 1,
             "revisions" => 1,
             "stations" => 2,
             "open" => 1,
             "needsYou" => 0,
             "editable" => true,
             "todayHref" => today
           } = shown(view)

    assert today == "/floors/#{ctx.floor.id}"
  end

  test "keeps the Revision named in the address", ctx do
    {:ok, _} = Revisions.fork_revision(ctx.customer, ctx.floor.default_revision_id)
    {:ok, view, _html} = live(ctx.conn, ~p"/dev/floors/#{ctx.floor.id}?revision=2")

    assert %{"revision" => 2, "defaultRevision" => 1, "todayHref" => today} = shown(view)
    assert today == "/floors/#{ctx.floor.id}?revision=2"

    render_patch(view, ~p"/dev/floors/#{ctx.floor.id}")
    assert shown(view)["revision"] == 1
  end

  test "answers not found for an unknown Revision or Floor", ctx do
    assert_error_sent 404, fn -> get(ctx.conn, ~p"/dev/floors/#{ctx.floor.id}?revision=9") end
    assert_error_sent 404, fn -> get(ctx.conn, ~p"/dev/floors/#{ctx.floor.id}?revision=x") end
    assert_error_sent 404, fn -> get(ctx.conn, ~p"/dev/floors/not-a-floor") end
  end

  test "follows the Floor live", ctx do
    view = open(ctx)

    {:ok, _} = CrossContext.update_floor(ctx.customer, ctx.floor, %{"name" => "Renamed"})

    assert shown(view)["name"] == "Renamed"
  end

  describe "editing" do
    test "opens with the name and the default Revision, and closes", ctx do
      view = open(ctx)
      assert edit(view) == nil

      render_hook(view, "open_edit", %{})

      assert %{
               "name" => "Page Floor",
               "revisionId" => id,
               "revisions" => [%{"value" => id, "label" => "Revision 1"}],
               "confirming" => false
             } = edit(view)

      render_hook(view, "close_edit", %{})
      assert edit(view) == nil
    end

    test "saves the name", ctx do
      view = open_edit(ctx)

      save(view, ctx, "Renamed")

      assert edit(view) == nil
      assert shown(view)["name"] == "Renamed"
    end

    test "shows what is wrong with the name, until it is edited", ctx do
      view = open_edit(ctx)

      save(view, ctx, "")
      assert edit(view)["nameError"] == "can't be blank"
      assert shown(view)["name"] == "Page Floor"

      render_hook(view, "change_floor", %{"floor" => params(ctx, "A")})
      assert %{"nameError" => nil, "name" => "A"} = edit(view)
    end

    test "says why a Revision cannot be the default", ctx do
      {:ok, floor} = CrossContext.create_floor(ctx.customer, %{"name" => "Bare"})
      {:ok, second} = Revisions.fork_revision(ctx.customer, floor.default_revision_id)
      {:ok, view, _html} = live(ctx.conn, ~p"/dev/floors/#{floor.id}")
      render_hook(view, "open_edit", %{})

      render_hook(view, "save_floor", %{
        "floor" => %{"name" => "Bare", "default_revision_id" => to_string(second.id)}
      })

      assert edit(view)["revisionError"] =~ "Revision 2 cannot be the default"
      assert shown(view)["defaultRevision"] == 1
    end

    test "is not offered to a member, and is refused if they ask anyway", ctx do
      conn = log_in_user(build_conn(), AcceptanceFixtures.user(:member))
      {:ok, view, _html} = live(conn, ~p"/dev/floors/#{ctx.floor.id}")
      refute shown(view)["editable"]

      render_hook(view, "open_edit", %{})
      save(view, ctx, "Mine now")

      assert edit(view)["error"] =~ "Only an Owner or an admin"
      assert shown(view)["name"] == "Page Floor"
    end
  end

  describe "deleting" do
    test "asks first, then deletes and goes to the Floors list", ctx do
      {:ok, floor} = CrossContext.create_floor(ctx.customer, %{"name" => "Doomed"})
      {:ok, view, _html} = live(ctx.conn, ~p"/dev/floors/#{floor.id}")
      render_hook(view, "open_edit", %{})

      render_hook(view, "ask_delete", %{})
      assert %{"confirming" => true, "floorName" => "Doomed"} = edit(view)

      render_hook(view, "keep_floor", %{})
      refute edit(view)["confirming"]

      render_hook(view, "ask_delete", %{})
      render_hook(view, "delete_floor", %{})

      assert_redirect(view, "/dev/floors")
      assert_raise Ecto.NoResultsError, fn -> Floors.get_floor!(ctx.customer, floor.id) end
    end

    test "says that a Floor with Work Orders cannot be deleted", ctx do
      submit(ctx)
      settle(ctx)
      view = open_edit(ctx)

      render_hook(view, "ask_delete", %{})
      render_hook(view, "delete_floor", %{})

      assert %{"confirming" => false, "error" => error} = edit(view)
      assert error =~ "This Floor has Work Orders"
    end
  end

  test "closes the edit dialog when the Floor is deleted elsewhere", ctx do
    {:ok, floor} = CrossContext.create_floor(ctx.customer, %{"name" => "Vanishing"})
    {:ok, view, _html} = live(ctx.conn, ~p"/dev/floors/#{floor.id}")
    render_hook(view, "open_edit", %{})

    {:ok, _} = CrossContext.delete_floor(ctx.customer, Floors.get_floor!(ctx.customer, floor.id))

    assert edit(view) == nil

    assert LiveSvelte.Test.get_svelte(view, name: "PageNotices").props["flash"]["error"] ==
             "This Floor no longer exists."
  end

  test "answers not found for a deleted Floor", ctx do
    {:ok, floor} = CrossContext.create_floor(ctx.customer, %{"name" => "Gone"})
    {:ok, _} = ByID.mark_floor_deleted(ctx.customer, floor.id)

    assert_error_sent 404, fn -> get(ctx.conn, ~p"/dev/floors/#{floor.id}") end
  end

  test "a visitor is sent to log in", ctx do
    assert {:error, {:redirect, %{to: "/users/log-in"}}} =
             live(build_conn(), ~p"/dev/floors/#{ctx.floor.id}")
  end

  defp open(ctx) do
    {:ok, view, _html} = live(ctx.conn, ~p"/dev/floors/#{ctx.floor.id}")
    view
  end

  defp open_edit(ctx) do
    view = open(ctx)
    render_hook(view, "open_edit", %{})
    view
  end

  defp params(ctx, name),
    do: %{"name" => name, "default_revision_id" => to_string(ctx.floor.default_revision_id)}

  defp save(view, ctx, name), do: render_hook(view, "save_floor", %{"floor" => params(ctx, name)})

  defp props(view), do: LiveSvelte.Test.get_svelte(view, name: "FloorSummary").props

  defp shown(view), do: props(view)["floor"]

  defp edit(view), do: props(view)["edit"]
end
