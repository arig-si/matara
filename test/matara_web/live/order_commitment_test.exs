defmodule MataraWeb.OrderCommitmentTest do
  use MataraWeb.ConnCase, async: true

  import Phoenix.LiveViewTest

  alias Matara.{AcceptanceFixtures, Floors, Repo, Work}
  alias Matara.Accounts.Scope
  alias Matara.Work.Item

  @long_commitment """
  Prepare the release notes.
    Include migration steps & checks.
  Verify the package.
  Publish the release.
  """

  setup %{conn: conn} do
    owner = AcceptanceFixtures.person(:owner)
    scope = Scope.for_user(owner)
    {:ok, floor} = Floors.create_floor(scope, %{"name" => "Release Floor"})
    revision = floor.default_revision_id
    {:ok, %{data: [group]}} = Floors.list_groups(scope, revision, %{})

    {:ok, _station} =
      Floors.create_station(scope, revision, %{"group_id" => group.id, "name" => "build"})

    {:ok, order} =
      Work.submit_order(scope, %{
        "floor_id" => floor.id,
        "title" => "Publish the release",
        "request" => "Ship the release package",
        "budget_nano" => 100
      })

    %{conn: log_in_user(conn, owner), order: order, order_path: ~p"/orders/#{order.id}"}
  end

  test "the preview offers See more only while the browser confirms overflow", ctx do
    store_commitment(ctx.order, @long_commitment)
    {:ok, view, _html} = live(ctx.conn, ctx.order_path)

    assert text(view, "#order-commitment-preview > #order-commitment-text.order-commitment") ==
             String.trim(@long_commitment)

    refute has_element?(view, "#order-commitment-more")

    revision = revision(view)
    report_geometry(view, revision, true)
    assert has_element?(view, "a#order-commitment-more[data-phx-link=patch]", "See more")

    report_geometry(view, revision, false)
    refute has_element?(view, "#order-commitment-more")
  end

  test "a short commitment reported as fitting has no See more link", ctx do
    commitment = "Publish the release."
    store_commitment(ctx.order, commitment)
    {:ok, view, _html} = live(ctx.conn, ctx.order_path)

    report_geometry(view, revision(view), false)

    assert has_element?(view, "#order-commitment-label", "The Floor committed to")

    assert text(view, "#order-commitment-preview > #order-commitment-text.order-commitment") ==
             commitment

    refute has_element?(view, "#order-commitment-more")
  end

  test "missing and whitespace-only commitments have a fallback and no See more link", ctx do
    for commitment <- [nil, " \n  "] do
      store_commitment(ctx.order, commitment)
      {:ok, view, _html} = live(ctx.conn, ctx.order_path)

      assert has_element?(view, "#order-commitment-preview", "No commitment")
      refute has_element?(view, "#order-commitment-more")

      report_geometry(view, revision(view), true)
      refute has_element?(view, "#order-commitment-more")
    end
  end

  test "only a boolean report with the current revision can change overflow", ctx do
    store_commitment(ctx.order, @long_commitment)
    {:ok, view, _html} = live(ctx.conn, ctx.order_path)
    revision = revision(view)

    for invalid <- [
          %{"overflow" => true},
          %{"revision" => revision},
          %{"revision" => 15, "overflow" => true},
          %{"revision" => revision, "overflow" => "true"}
        ] do
      render_hook(view, "commitment_geometry", invalid)
      refute has_element?(view, "#order-commitment-more")
    end

    report_geometry(view, revision, true)
    assert has_element?(view, "#order-commitment-more")

    report_geometry(view, revision, "false")
    assert revision(view) == revision
    assert has_element?(view, "#order-commitment-more")
  end

  test "See more pushes and Close replaces the URL while preserving other parameters", ctx do
    store_commitment(ctx.order, @long_commitment)
    closed = ctx.order_path <> "?source=release%20notes&filter=ready"
    query = %{"source" => "release notes", "filter" => "ready"}
    {:ok, view, _html} = live(ctx.conn, closed)

    assert has_element?(view, "dialog#order-commitment-dialog[data-open=false]")
    report_geometry(view, revision(view), true)

    view
    |> element(
      "a#order-commitment-more[data-phx-link=patch][data-phx-link-state=push]",
      "See more"
    )
    |> render_click()

    opened = assert_order_patch(view, ctx.order_path, Map.put(query, "commitment", "open"))
    assert_open_dialog(view, @long_commitment)

    report_geometry(view, revision(view), false)
    refute has_element?(view, "#order-commitment-more")
    assert_open_dialog(view, @long_commitment)

    view
    |> element(
      "a#order-commitment-dialog-close[data-phx-link=patch][data-phx-link-state=replace]",
      "Close"
    )
    |> render_click()

    assert_order_patch(view, ctx.order_path, query)
    assert has_element?(view, "dialog#order-commitment-dialog[data-open=false]")

    render_patch(view, opened)
    assert_open_dialog(view, @long_commitment)

    render_patch(view, closed)
    assert has_element?(view, "dialog#order-commitment-dialog[data-open=false]")

    render_patch(view, closed <> "&commitment=closed")
    assert has_element?(view, "dialog#order-commitment-dialog[data-open=false]")
  end

  test "a direct open URL renders the complete dialog before any measurement", ctx do
    store_commitment(ctx.order, @long_commitment)
    open = ctx.order_path <> "?commitment=open"
    {:ok, view, _html} = live(ctx.conn, open)

    refute has_element?(view, "#order-commitment-more")
    assert_open_dialog(view, @long_commitment)

    {:ok, remounted, _html} = live(ctx.conn, open)
    refute revision(remounted) == revision(view)
    assert_open_dialog(remounted, @long_commitment)
  end

  test "identical history and heartbeat updates keep confirmed overflow and its revision", ctx do
    store_commitment(ctx.order, @long_commitment)
    {:ok, view, _html} = live(ctx.conn, ctx.order_path)
    revision = revision(view)

    report_geometry(view, revision, true)
    assert has_element?(view, "#order-commitment-more")

    for kind <- [:history_changed, :heartbeat_changed] do
      send(view.pid, {kind, ctx.order.id})
      assert revision(view) == revision
      assert has_element?(view, "#order-commitment-more")
    end
  end

  test "history and heartbeat reload changed text in the open dialog and invalidate overflow",
       ctx do
    store_commitment(ctx.order, @long_commitment)
    {:ok, view, _html} = live(ctx.conn, ctx.order_path <> "?commitment=open")
    assert_open_dialog(view, @long_commitment)
    report_geometry(view, revision(view), true)

    for {kind, commitment} <- [
          {:history_changed, "Review the migration.\n  Publish a draft."},
          {:heartbeat_changed, "Review the draft.\n  Publish the package."}
        ] do
      old_revision = revision(view)
      assert has_element?(view, "#order-commitment-more")

      store_commitment(ctx.order, commitment)
      send(view.pid, {kind, ctx.order.id})

      assert_open_dialog(view, commitment)
      assert text(view, "#order-commitment-text") == commitment
      current_revision = revision(view)
      refute current_revision == old_revision
      refute has_element?(view, "#order-commitment-more")

      report_geometry(view, old_revision, true)
      refute has_element?(view, "#order-commitment-more")

      report_geometry(view, current_revision, true)
      assert has_element?(view, "#order-commitment-more")
    end
  end

  defp store_commitment(order, commitment) do
    # Keep the write silent so the test can deliver the specific reload notification.
    Item
    |> Repo.get!(order.root_item_id)
    |> Ecto.Changeset.change(commitment: commitment)
    |> Repo.update!()
  end

  defp report_geometry(view, revision, overflow) do
    render_hook(view, "commitment_geometry", %{"revision" => revision, "overflow" => overflow})
  end

  defp assert_order_patch(view, path, params) do
    destination = assert_patch(view)
    assert %URI{path: ^path, query: query} = URI.parse(destination)
    assert URI.decode_query(query) == params
    destination
  end

  defp revision(view) do
    assert [revision] =
             view
             |> nodes("[data-commitment-revision]")
             |> LazyHTML.attribute("data-commitment-revision")

    refute revision == ""
    revision
  end

  defp assert_open_dialog(view, commitment) do
    assert has_element?(
             view,
             "dialog#order-commitment-dialog[data-open=true][aria-labelledby=order-commitment-dialog-title]"
           )

    assert has_element?(
             view,
             "#order-commitment-dialog #order-commitment-dialog-title",
             "The Floor committed to"
           )

    assert has_element?(view, "#order-commitment-dialog #order-commitment-dialog-close")

    assert text(view, "#order-commitment-dialog #order-commitment-dialog-text") ==
             String.trim(commitment)
  end

  defp text(view, selector) do
    view |> nodes(selector) |> LazyHTML.text() |> String.trim()
  end

  defp nodes(view, selector) do
    view |> render() |> LazyHTML.from_document() |> LazyHTML.query(selector)
  end
end
