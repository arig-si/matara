defmodule MataraWeb.OrderRequestTest do
  use MataraWeb.ConnCase, async: true

  import Phoenix.LiveViewTest

  alias Matara.{AcceptanceFixtures, CrossContext, Repo, Revisions, WorkProjections}
  alias Matara.Accounts
  alias Matara.Work.{Evented, Views}
  alias Matara.Work.Evented.Text

  @request """
  # Release plan

  - Verify the package.
  - Run `check release`.

  Read the [guide](https://example.com/guide).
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
        "request" => @request,
        "budget_nano" => 100
      })

    WorkProjections.settle(projections)

    %{conn: log_in_user(conn, owner), order: order, path: ~p"/orders/#{order.id}"}
  end

  test "Read full request sits directly below the preview and before the facts only on overflow",
       %{conn: conn, path: path} do
    {:ok, view, _html} = live(conn, path)

    assert text(view, "header.order-head .order-request") == String.trim(@request)
    refute has_element?(view, "header.order-head .order-request *")
    refute has_element?(view, "#order-request-more")

    revision = request_revision(view)
    report_geometry(view, revision, false)
    refute has_element?(view, "#order-request-more")

    report_geometry(view, revision, true)

    assert has_element?(
             view,
             "header.order-head [data-request-revision] + a#order-request-more",
             "Read full request"
           )

    assert has_element?(view, ~s(header.order-head ~ section[aria-label="Work Order facts"]))

    report_geometry(view, revision, false)
    refute has_element?(view, "#order-request-more")
  end

  test "a short request measured as fitting has no Read full request link",
       %{conn: conn, order: order, path: path} do
    store_root(order, request: "Ship the release.")
    {:ok, view, _html} = live(conn, path)

    assert has_element?(view, ".order-request", "Ship the release.")
    report_geometry(view, request_revision(view), false)
    refute has_element?(view, "#order-request-more")
  end

  test "a whitespace-only request can overflow and opens without the missing-request fallback",
       %{conn: conn, order: order, path: path} do
    store_root(order, request: " \n \n \n ")
    {:ok, view, _html} = live(conn, path)

    refute has_element?(view, "#order-request-more")
    report_geometry(view, request_revision(view), true)
    assert has_element?(view, "#order-request-more", "Read full request")

    {:ok, direct, _html} = live(conn, path <> "?request=open")

    assert has_element?(
             direct,
             "dialog#order-request-dialog[data-open=true] .order-dialog-markdown"
           )

    refute has_element?(
             direct,
             "dialog#order-request-dialog .order-dialog-markdown",
             "No request"
           )
  end

  test "the request link pushes the URL and Close replaces it while preserving other parameters",
       %{conn: conn, path: path} do
    closed = path <> "?source=release%20notes"
    {:ok, view, _html} = live(conn, closed)
    refute has_element?(view, "dialog#order-request-dialog[data-open=true]")

    report_geometry(view, request_revision(view), true)

    view
    |> element(
      "a#order-request-more[data-phx-link=patch][data-phx-link-state=push]",
      "Read full request"
    )
    |> render_click()

    opened = assert_patch(view)
    assert %URI{path: ^path, query: open_query} = URI.parse(opened)
    assert URI.decode_query(open_query) == %{"source" => "release notes", "request" => "open"}
    assert has_element?(view, "dialog#order-request-dialog[data-open=true]")

    view
    |> element(
      "a#order-request-dialog-close[data-phx-link=patch][data-phx-link-state=replace]",
      "Close"
    )
    |> render_click()

    assert %URI{path: ^path, query: close_query} = URI.parse(assert_patch(view))
    assert URI.decode_query(close_query) == %{"source" => "release notes"}
    refute has_element?(view, "dialog#order-request-dialog[data-open=true]")

    render_patch(view, opened)
    assert has_element?(view, "dialog#order-request-dialog[data-open=true]")

    render_patch(view, closed)
    refute has_element?(view, "dialog#order-request-dialog[data-open=true]")

    render_patch(view, closed <> "&request=closed")
    refute has_element?(view, "dialog#order-request-dialog[data-open=true]")
  end

  test "a direct open URL shows the request before measurement and keeps it open on live updates",
       %{conn: conn, order: order, path: path} do
    {:ok, view, _html} = live(conn, path <> "?request=open")

    assert has_element?(
             view,
             "dialog#order-request-dialog[data-open=true][aria-labelledby=order-request-dialog-title] h2#order-request-dialog-title",
             "Work Order request"
           )

    assert has_element?(view, "dialog#order-request-dialog h3", "Release plan")
    refute has_element?(view, "#order-request-more")
    old_revision = request_revision(view)
    report_geometry(view, old_revision, true)
    assert has_element?(view, "#order-request-more")

    send(view.pid, {:work_order_heartbeats, order.id})
    assert has_element?(view, "dialog#order-request-dialog[data-open=true]")
    assert request_revision(view) == old_revision
    assert has_element?(view, "#order-request-more")

    store_root(order, request: "Publish the **updated release notes**.")
    send(view.pid, {:work_order_history, order.id})

    assert has_element?(
             view,
             "dialog#order-request-dialog[data-open=true] strong",
             "updated release notes"
           )

    assert has_element?(view, ".order-request", "Publish the **updated release notes**.")
    refute has_element?(view, "dialog#order-request-dialog h3", "Release plan")
    refute has_element?(view, "#order-request-more")
    new_revision = request_revision(view)
    refute new_revision == old_revision

    report_geometry(view, old_revision, true)
    refute has_element?(view, "#order-request-more")

    report_geometry(view, new_revision, true)
    assert has_element?(view, "#order-request-more")
  end

  test "each dialog link selects its dialog and conflicting URL flags open only one",
       %{conn: conn, order: order, path: path} do
    store_root(order, commitment: "Verify the package and publish the release.")
    {:ok, view, _html} = live(conn, path <> "?commitment=open")
    assert open_dialog_ids(view) == ["order-commitment-dialog"]

    report_geometry(view, request_revision(view), true)
    refute has_element?(view, "#order-commitment-more")
    view |> element("#order-request-more") |> render_click()
    assert open_dialog_ids(view) == ["order-request-dialog"]

    [commitment_revision] =
      view
      |> nodes("[data-commitment-revision]")
      |> LazyHTML.attribute("data-commitment-revision")

    render_hook(view, "commitment_geometry", %{
      "revision" => commitment_revision,
      "overflow" => true
    })

    view |> element("#order-commitment-more") |> render_click()
    assert open_dialog_ids(view) == ["order-commitment-dialog"]

    render_patch(view, path <> "?request=open&commitment=open")
    assert [id] = open_dialog_ids(view)
    assert id in ["order-request-dialog", "order-commitment-dialog"]
  end

  test "the request dialog renders rich Markdown and sanitises raw HTML and unsafe links",
       %{conn: conn, order: order, path: path} do
    raw_markdown = """
    <strong>Raw HTML</strong>
    <script type="text/plain">Raw script element</script>

    [Unsafe destination](javascript:void(0))
    """

    store_root(order, request: @request <> "\n" <> raw_markdown)

    {:ok, view, _html} = live(conn, path <> "?request=open")

    assert has_element?(view, "dialog#order-request-dialog h3", "Release plan")

    assert Enum.map(nodes(view, "dialog#order-request-dialog ul > li"), &LazyHTML.text/1) == [
             "Verify the package.",
             "Run check release."
           ]

    assert text(view, "dialog#order-request-dialog li code") == "check release"

    assert has_element?(
             view,
             ~s(dialog#order-request-dialog a[href="https://example.com/guide"]),
             "guide"
           )

    refute has_element?(
             view,
             "dialog#order-request-dialog strong, dialog#order-request-dialog script"
           )

    hrefs = view |> nodes("dialog#order-request-dialog a[href]") |> LazyHTML.attribute("href")

    refute Enum.any?(hrefs, fn href ->
             href
             |> String.trim_leading()
             |> String.downcase()
             |> String.starts_with?("javascript:")
           end)
  end

  defp store_root(order, attrs) do
    for {field, body} <- attrs, do: store_text(order, field, body)
  end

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

  defp request_revision(view) do
    assert [revision] =
             view
             |> nodes("[data-request-revision]")
             |> LazyHTML.attribute("data-request-revision")

    refute revision == ""
    revision
  end

  defp report_geometry(view, revision, overflow) do
    render_hook(view, "request_geometry", %{"revision" => revision, "overflow" => overflow})
  end

  defp open_dialog_ids(view) do
    view |> nodes("dialog[data-open=true]") |> LazyHTML.attribute("id")
  end

  defp text(view, selector) do
    view |> nodes(selector) |> LazyHTML.text() |> String.trim()
  end

  defp nodes(view, selector) do
    view |> render() |> LazyHTML.from_document() |> LazyHTML.query(selector)
  end
end
