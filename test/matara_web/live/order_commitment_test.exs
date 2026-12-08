defmodule MataraWeb.OrderCommitmentTest do
  use MataraWeb.ConnCase, async: true

  import Phoenix.LiveViewTest

  alias Matara.{AcceptanceFixtures, CrossContext, Repo, Revisions, WorkProjections}
  alias Matara.Accounts
  alias Matara.Work.{Evented, Views}
  alias Matara.Work.Evented.Text

  @long_commitment """
  Prepare the release notes.
    Include migration steps & checks.
  Verify the package.
  Publish the release.
  """

  setup %{conn: conn} do
    owner = AcceptanceFixtures.person(:owner)
    scope = Accounts.scope_for_user(owner)
    projections = WorkProjections.start()
    {:ok, floor} = CrossContext.create_floor(scope, %{"name" => "Release Floor"})
    revision = floor.default_revision_id
    {:ok, %{data: [group]}} = Revisions.list_groups(scope, revision, %{})

    {:ok, _station} =
      Revisions.create_station(scope, revision, %{"group_id" => group.id, "name" => "build"})

    {:ok, order} =
      Evented.submit_work_order(scope, %{
        "floor_id" => floor.id,
        "title" => "Publish the release",
        "request" => "Ship the release package",
        "budget_nano" => 100
      })

    WorkProjections.settle(projections)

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

  test "the open dialog renders Markdown blocks, a table and an HTTPS link", ctx do
    store_commitment(ctx.order, """
    Review the **release notes** and read the [guide](https://example.com/guide).

    > Test the upgrade first.

    - Back up the database.
    - Apply the migration.

    ```text
    check release
    ```

    | Step   | Status |
    | ------ | ------ |
    | Verify | Ready  |
    """)

    {:ok, view, _html} = live(ctx.conn, ctx.order_path <> "?commitment=open")

    assert has_element?(view, "#order-commitment-dialog-text strong", "release notes")

    assert has_element?(
             view,
             ~s(#order-commitment-dialog-text a[href="https://example.com/guide"]),
             "guide"
           )

    assert has_element?(
             view,
             "#order-commitment-dialog-text blockquote",
             "Test the upgrade first."
           )

    assert Enum.map(nodes(view, "#order-commitment-dialog-text ul > li"), &LazyHTML.text/1) == [
             "Back up the database.",
             "Apply the migration."
           ]

    assert text(view, "#order-commitment-dialog-text pre > code") == "check release"

    assert Enum.map(nodes(view, "#order-commitment-dialog-text table tr th"), &LazyHTML.text/1) ==
             ["Step", "Status"]

    assert Enum.map(nodes(view, "#order-commitment-dialog-text table tr td"), &LazyHTML.text/1) ==
             ["Verify", "Ready"]
  end

  test "Markdown heading levels fit below the dialog title and within HTML's heading range",
       ctx do
    store_commitment(ctx.order, """
    # Release plan

    ## Verification

    ###### Final detail
    """)

    {:ok, view, _html} = live(ctx.conn, ctx.order_path <> "?commitment=open")

    assert has_element?(view, "#order-commitment-dialog h2#order-commitment-dialog-title")

    refute has_element?(
             view,
             "#order-commitment-dialog-text h1, #order-commitment-dialog-text h2"
           )

    assert has_element?(view, "#order-commitment-dialog-text h3", "Release plan")
    assert has_element?(view, "#order-commitment-dialog-text h4", "Verification")
    assert has_element?(view, "#order-commitment-dialog-text h6", "Final detail")
  end

  test "untrusted Markdown cannot add raw HTML elements or javascript links to the dialog", ctx do
    store_commitment(ctx.order, """
    Review the release notes.

    <strong>Raw HTML</strong>

    <script type="text/plain">Raw script element</script>

    [Unsafe destination](javascript:void(0))
    """)

    {:ok, view, _html} = live(ctx.conn, ctx.order_path <> "?commitment=open")

    assert has_element?(view, "#order-commitment-dialog-text", "Review the release notes.")
    refute has_element?(view, "#order-commitment-dialog-text strong")
    refute has_element?(view, "#order-commitment-dialog-text script")

    hrefs = view |> nodes("#order-commitment-dialog-text a[href]") |> LazyHTML.attribute("href")

    refute Enum.any?(hrefs, fn href ->
             href
             |> String.trim_leading()
             |> String.downcase()
             |> String.starts_with?("javascript:")
           end)
  end

  test "single newlines in plain commitment text render as semantic line breaks", ctx do
    store_commitment(ctx.order, """
    Review the migration.
    Check the package.
    Publish the release.
    """)

    {:ok, view, _html} = live(ctx.conn, ctx.order_path <> "?commitment=open")

    assert [{"p", _, [first, {"br", _, []}, second, {"br", _, []}, third]}] =
             view |> nodes("#order-commitment-dialog-text p") |> LazyHTML.to_tree()

    assert String.trim(first) == "Review the migration."
    assert String.trim(second) == "Check the package."
    assert String.trim(third) == "Publish the release."
  end

  test "the commitment preview keeps the original Markdown source when the dialog is open", ctx do
    commitment = """
    # Release plan
    **Read** the [guide](https://example.com/guide).
    """

    store_commitment(ctx.order, commitment)
    {:ok, view, _html} = live(ctx.conn, ctx.order_path <> "?commitment=open")

    assert text(view, "#order-commitment-preview > #order-commitment-text.order-commitment") ==
             String.trim(commitment)

    refute has_element?(view, "#order-commitment-preview #order-commitment-text *")
  end

  test "an open dialog renders the latest Markdown after a history update", ctx do
    store_commitment(ctx.order, "Prepare the release notes.")
    {:ok, view, _html} = live(ctx.conn, ctx.order_path <> "?commitment=open")
    assert_open_dialog(view, "Prepare the release notes.")

    store_commitment(ctx.order, "Publish the **updated release notes**.")
    send(view.pid, {:work_order_history, ctx.order.id})

    assert has_element?(view, "dialog#order-commitment-dialog[data-open=true]")
    assert has_element?(view, "#order-commitment-dialog-text strong", "updated release notes")
    assert text(view, "#order-commitment-dialog-text") == "Publish the updated release notes."
  end

  test "identical history and heartbeat updates keep confirmed overflow and its revision", ctx do
    store_commitment(ctx.order, @long_commitment)
    {:ok, view, _html} = live(ctx.conn, ctx.order_path)
    revision = revision(view)

    report_geometry(view, revision, true)
    assert has_element?(view, "#order-commitment-more")

    for kind <- [:work_order_history, :work_order_heartbeats] do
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
          {:work_order_history, "Review the migration.\n  Publish a draft."},
          {:work_order_heartbeats, "Review the draft.\n  Publish the package."}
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

  defp store_commitment(order, commitment), do: store_text(order, :commitment, commitment)

  defp store_text(order, field, body) do
    root = Repo.get!(Views.WorkItem, order.root_work_item_id)
    text_id = body && Text.id(root.work_order_id, body)

    if body,
      do:
        Repo.insert!(%Text{id: text_id, work_order_id: root.work_order_id, body: body},
          on_conflict: :nothing
        )

    root |> Ecto.Changeset.change([{:"#{field}_text_id", text_id}]) |> Repo.update!()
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

    rendered_text =
      view
      |> nodes("#order-commitment-dialog #order-commitment-dialog-text")
      |> LazyHTML.text(separator: " ")

    assert String.split(rendered_text) == String.split(commitment)
  end

  defp text(view, selector) do
    view |> nodes(selector) |> LazyHTML.text() |> String.trim()
  end

  defp nodes(view, selector) do
    view |> render() |> LazyHTML.from_document() |> LazyHTML.query(selector)
  end
end
