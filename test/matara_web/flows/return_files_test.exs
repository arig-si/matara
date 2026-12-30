defmodule MataraWeb.ReturnFilesTest do
  use MataraWeb.ConnCase, async: true

  import Matara.FloorsFixtures, only: [unique_floor_name: 1]
  import MataraWeb.WorkItemMcpCase, only: [call_tool: 3]
  import Phoenix.LiveViewTest, only: [live: 2]

  alias Matara.AcceptanceFixtures
  alias Matara.Access
  alias Matara.Accounts
  alias Matara.ByID
  alias Matara.CrossContext
  alias Matara.Revisions
  alias Matara.Work
  alias Matara.WorkSubscribers
  alias MataraWeb.WorkItemMcp.Tools.Accept
  alias MataraWeb.WorkItemMcp.Tools.CreateWorkItem
  alias MataraWeb.WorkItemMcp.Tools.Inbox
  alias MataraWeb.WorkItemMcp.Tools.ReturnResult

  @moduletag :tmp_dir

  setup do
    owner = :owner |> AcceptanceFixtures.user() |> Accounts.scope_for_user()
    customer = :member |> AcceptanceFixtures.user() |> Accounts.scope_for_user()
    {:ok, floor} = CrossContext.create_floor(owner, %{"name" => unique_floor_name("Returns")})
    revision = floor.default_revision_id
    {:ok, %{data: [top]}} = Revisions.list_groups(owner, revision, %{})

    {:ok, group} =
      ByID.create_group(owner, revision, %{"name" => "build", "parent_group_id" => top.id})

    for {name, group_id} <- [{"lead", top.id}, {"build", group.id}, {"pack", group.id}] do
      assert {:ok, _} =
               ByID.create_station(owner, revision, %{"name" => name, "group_id" => group_id})
    end

    attrs = %{
      "floor_id" => floor.id,
      "title" => "Delivery",
      "request" => "Prepare a delivery",
      "budget_nano" => 1_000_000_000
    }

    assert {:ok, order, _} = submit_work_order(customer, attrs)
    item_id = to_string(order.root_work_item_id)
    supplier = worker_scope(item_id)
    commit(supplier, item_id)

    %{customer: customer, item_id: item_id, order_id: to_string(order.id), supplier: supplier}
  end

  test "only an explicit current return delivers Files one hop at a time", ctx do
    parent = child_in_work(ctx.supplier, "build", 300_000_000)
    leaf = child_in_work(parent.scope, "pack", 100_000_000)
    sibling = child_in_work(ctx.supplier, "build", 100_000_000)
    root = worker_conn(ctx.supplier)
    recipient = browser(ctx.customer.user)
    reviewer = AcceptanceFixtures.user(:member)
    order = Work.get_work_order!(ctx.customer, ctx.order_id)

    first_bytes = "# A newly created report\n"
    first = upload(ctx, leaf.scope, "report.MD", first_bytes)
    second = upload(ctx, leaf.scope, "notes.txt", "Another new file")
    assert upload(ctx, leaf.scope, "copy.MD", first_bytes) == first

    leaf_url = delivery(leaf.id, 1, 0)
    assert get(worker_conn(parent.scope), leaf_url).status == 404

    assert {:ok, _} =
             return_files(leaf.scope, [file("report.MD", first), file("notes.txt", second)])

    assert {:ok, inbox} = call_tool(Inbox, parent.scope, %{})

    for value <- ["report.MD", first, leaf_url, "notes.txt", second, delivery(leaf.id, 1, 1)] do
      assert inbox =~ value
    end

    assert response(get(worker_conn(parent.scope), leaf_url), 200) == first_bytes

    assert response(get(worker_conn(parent.scope), delivery(leaf.id, 1, 1)), 200) ==
             "Another new file"

    for denied <- [root, worker_conn(sibling.scope)] do
      assert get(denied, leaf_url).status == 404
    end

    assert get(worker_conn(parent.scope), "/worker/v1/files/#{first}").status == 404
    refute recipient |> props(ctx.order_id) |> JSON.encode!() =~ "report.MD"
    assert get(recipient, download(ctx.order_id, 1, 0)).status == 404

    accept(parent.scope, leaf.id)
    assert response(get(worker_conn(parent.scope), leaf_url), 200) == first_bytes
    assert get(root, leaf_url).status == 404

    assert {:error, _} =
             call_tool(CreateWorkItem, parent.scope, %{
               "supplier" => "pack",
               "title" => "Next",
               "request" => "Read the File.",
               "acceptance" => "Read it.",
               "budget_nano" => 1,
               "attachments" => [file("child-input.md", first)]
             })

    assert {:ok, _} = return_files(parent.scope, [file("parent-report.md", first)])
    parent_url = delivery(parent.id, 1, 0)
    assert response(get(root, parent_url), 200) == first_bytes
    assert get(root, delivery(parent.id, 1, 1)).status == 404
    accept(ctx.supplier, parent.id)
    assert get(recipient, download(ctx.order_id, 1, 0)).status == 404

    # A mixed return must not partially deliver its authorized entry.
    assert {:error, _} =
             return_files(ctx.supplier, [
               file("root-report.md", first),
               file("bypass.txt", second)
             ])

    assert get(recipient, download(ctx.order_id, 1, 0)).status == 404
    assert {:ok, _} = return_files(ctx.supplier, [file("root-report.md", first)])

    url = download(ctx.order_id, 1, 0)
    conn = get(recipient, url)
    assert response(conn, 200) == first_bytes
    assert_private(conn)
    assert ["application/octet-stream" <> _] = get_resp_header(conn, "content-type")
    assert ["attachment" <> disposition] = get_resp_header(conn, "content-disposition")
    assert disposition =~ "root-report.md"
    assert get(recipient, download(ctx.order_id, 1, 1)).status == 404

    assert [%{"label" => "root-report.md", "downloadUrl" => ^url}] =
             props(recipient, ctx.order_id)["outcome"]["files"]

    assert get(browser(reviewer), url).status == 404
    assert get(browser(reviewer), preview(ctx.order_id, 1, 0)).status == 404
    reviewer_props = props(browser(reviewer), ctx.order_id)
    assert reviewer_props["outcome"]["files"] == []
    refute JSON.encode!(reviewer_props) =~ "root-report.md"

    {owner, owner_token} = AcceptanceFixtures.owner_fixture()
    assert get(browser(owner), "/floors/#{order.floor_id}/files/#{first}").status == 404

    for path <- [
          "/items/#{ctx.item_id}",
          "/orders/#{ctx.order_id}/history",
          "/floors/#{order.floor_id}/files"
        ] do
      conn = AcceptanceFixtures.request(owner_token, :get, path)
      assert response(conn, 200)
      refute conn.resp_body =~ "root-report.md"
      refute conn.resp_body =~ first
    end

    decision = decide(ctx, "accept", %{})
    refute decision.resp_body =~ "root-report.md"
    assert response(get(recipient, url), 200) == first_bytes
  end

  test "rejection revokes old paths and the next text-only return has no Files", ctx do
    recipient = browser(ctx.customer.user)
    digest = upload(ctx, ctx.supplier, "old.md", "Old delivery")
    assert {:ok, _} = return_files(ctx.supplier, [file("old.md", digest)])
    url = download(ctx.order_id, 1, 0)
    assert response(get(recipient, url), 200) == "Old delivery"

    decide(ctx, "reject", %{"reason" => "Try again"})
    assert get(recipient, url).status == 404
    assert get(recipient, preview(ctx.order_id, 1, 0)).status == 404

    assert {:error, _} = return_files(ctx.supplier, [file("retry.md", digest)])

    assert {:ok, %{"result" => "Text only"}} =
             call_tool(ReturnResult, ctx.supplier, %{"result" => "Text only"})

    assert get(recipient, url).status == 404
    assert get(recipient, download(ctx.order_id, 2, 0)).status == 404
    assert props(recipient, ctx.order_id)["outcome"]["files"] == []

    assert upload_response(ctx, ctx.supplier, "closed.txt", "Too late").status in 400..499
  end

  test "previews require safe bytes, declared suffixes and bounded sizes", ctx do
    png =
      Base.decode64!(
        "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+a2ioAAAAASUVORK5CYII="
      )

    markdown =
      "# Report\n\n<script>notRun()</script>\n\n![remote](https://example.invalid/pixel.png)\n"

    files = [
      {"report.MARKDOWN", markdown},
      {"image.PNG", png},
      {"spoof.png", "<html>not a PNG</html>"},
      {"invalid.md", <<255, 0>>},
      {"large.md", String.duplicate("a", 256 * 1024 + 1)},
      {"active.svg", "<svg xmlns=\"http://www.w3.org/2000/svg\"></svg>"}
    ]

    refs = for {label, bytes} <- files, do: file(label, upload(ctx, ctx.supplier, label, bytes))
    assert {:ok, _} = return_files(ctx.supplier, refs)
    recipient = browser(ctx.customer.user)
    previews = for f <- props(recipient, ctx.order_id)["outcome"]["files"], do: f["preview"]
    markdown_url = preview(ctx.order_id, 1, 0)
    image_url = preview(ctx.order_id, 1, 1)
    spoof_url = preview(ctx.order_id, 1, 2)
    invalid_url = preview(ctx.order_id, 1, 3)

    assert [
             %{"kind" => "markdown", "url" => ^markdown_url},
             %{"kind" => "image", "url" => ^image_url},
             %{"kind" => "image", "url" => ^spoof_url},
             %{"kind" => "markdown", "url" => ^invalid_url},
             nil,
             nil
           ] = previews

    md = get(recipient, markdown_url)
    assert %{"sanitizedHtml" => html} = json_response(md, 200)
    assert_private(md)
    assert html =~ "<h1"
    assert html =~ "Report"
    refute html =~ "<script"
    refute html =~ "<img"

    image = get(recipient, image_url)
    assert response(image, 200) == png
    assert_private(image)
    assert ["image/png" <> _] = get_resp_header(image, "content-type")

    refute Enum.any?(
             get_resp_header(image, "content-disposition"),
             &String.starts_with?(&1, "attachment")
           )

    for position <- 2..3 do
      assert get(recipient, preview(ctx.order_id, 1, position)).status == 415
    end

    for position <- 4..5 do
      assert get(recipient, preview(ctx.order_id, 1, position)).status in [404, 415]
    end

    for position <- 2..5 do
      {_label, bytes} = Enum.at(files, position)
      conn = get(recipient, download(ctx.order_id, 1, position))
      assert response(conn, 200) == bytes
      assert ["attachment" <> _] = get_resp_header(conn, "content-disposition")
    end
  end

  defp child_in_work(parent, station, budget) do
    attrs = %{
      "supplier" => station,
      "title" => "Build",
      "request" => "Build the delivery",
      "acceptance" => "It builds",
      "budget_nano" => budget
    }

    assert {:ok, child} = create_child(parent, parent.subject_id, attrs)
    id = to_string(child.id)
    scope = worker_scope(id)
    commit(scope, id)
    %{id: id, scope: scope}
  end

  defp commit(scope, id) do
    assert {:ok, %{state: "in_work"}} = act(scope, id, "commit", %{"understanding" => "Ready"})
  end

  defp accept(scope, id) do
    assert {:ok, %{"state" => "accepted"}} = call_tool(Accept, scope, %{"work_item_id" => id})
  end

  defp return_files(scope, files),
    do: call_tool(ReturnResult, scope, %{"result" => "Done", "attachments" => files})

  defp file(label, digest), do: %{"label" => label, "file_sha256" => digest}

  defp decide(ctx, action, args) do
    %{token: token} = AcceptanceFixtures.user_token(ctx.customer.user)
    conn = AcceptanceFixtures.request(token, :post, "/items/#{ctx.item_id}/#{action}", args)
    assert response(conn, 200)
    conn
  end

  defp props(conn, order_id) do
    WorkSubscribers.run(WorkSubscribers.all())
    {:ok, view, _html} = live(conn, "/orders/#{order_id}")
    LiveSvelte.Test.get_svelte(view, name: "OrderSummary").props
  end

  defp browser(user), do: log_in_user(build_conn(), user)

  defp worker_conn(scope) do
    {:ok, %{token: token}} = Access.create_token(%{principal: scope.principal})
    authorize(build_conn(), token)
  end

  defp upload(ctx, scope, label, bytes) do
    expected = :sha256 |> :crypto.hash(bytes) |> Base.encode16(case: :lower)

    assert %{"file_sha256" => ^expected} =
             json_response(upload_response(ctx, scope, label, bytes), 201)

    expected
  end

  defp upload_response(ctx, scope, label, bytes) do
    path = Path.join(ctx.tmp_dir, label)
    File.write!(path, bytes)
    upload = %Plug.Upload{path: path, filename: label, content_type: "application/octet-stream"}

    scope
    |> worker_conn()
    |> put_req_header("content-type", "multipart/form-data")
    |> post("/worker/v1/return_files", %{"file" => upload})
  end

  # These routes are the contract under test and do not yet exist on the base branch.
  defp delivery(id, attempt, position), do: "/worker/v1/returns/#{id}/#{attempt}/#{position}"

  defp download(id, attempt, position),
    do: "/orders/#{id}/returns/#{attempt}/#{position}/download"

  defp preview(id, attempt, position), do: "/orders/#{id}/returns/#{attempt}/#{position}/preview"

  defp assert_private(conn) do
    assert get_resp_header(conn, "x-content-type-options") == ["nosniff"]

    directives =
      conn |> get_resp_header("cache-control") |> Enum.join(",") |> String.split(~r/\s*,\s*/)

    assert "private" in directives
    assert "no-store" in directives
  end
end
