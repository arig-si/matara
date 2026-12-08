defmodule MataraWeb.OrderApprovalsTest do
  use MataraWeb.ConnCase, async: false

  import Matara.AcceptanceFixtures
  import Phoenix.LiveViewTest

  alias Matara.{CrossContext, WorkProjections}
  alias Matara.Work.Evented

  setup do
    projections = WorkProjections.start()
    {owner, person} = owner_fixture()
    runtime = runtime_fixture(owner)
    %{"id" => floor} = resource(person, :post, "/floors", %{"name" => "Approval Floor"})
    [%{"id" => revision}] = resource(person, :get, "/floors/#{floor}/revisions")
    [%{"id" => group}] = resource(person, :get, "/revisions/#{revision}/groups")

    %{"id" => station} =
      resource(person, :post, "/revisions/#{revision}/stations", %{
        "group_id" => group,
        "name" => "build"
      })

    resource(person, :patch, "/groups/#{group}", %{"root_station_id" => station})

    %{"id" => order, "root_item_id" => item_id} =
      resource(person, :post, "/orders", %{
        "floor_id" => floor,
        "title" => "Build the feature",
        "request" => "Prepare the feature.",
        "budget_nano" => 100
      })

    item = "/items/#{item_id}"
    %{"token" => runner} = resource(runtime, :post, item <> "/runner-token", %{"run" => 1})
    resource(runtime, :put, item <> "/actual", %{"value" => "running", "run" => 1})
    session = Ecto.UUID.generate()

    %{"epoch" => epoch} =
      resource(runner, :get, item <> "/approval-session?run=1")

    resource(runner, :put, item <> "/approval-session", %{
      "run" => 1,
      "runner_session_id" => session,
      "expected_epoch" => epoch
    })

    WorkProjections.settle(projections)

    %{
      projections: projections,
      owner: owner,
      person: person,
      runtime: runtime,
      order: order,
      item: item,
      item_id: item_id,
      runner: runner,
      session: session,
      epoch: epoch
    }
  end

  test "an unsupported permission appears once in live history without waiting for a person",
       ctx do
    assert {:ok, view, _} = live(log_in_user(ctx.conn, ctx.owner), ~p"/orders/#{ctx.order}")
    request_id = Ecto.UUID.generate()
    path = ctx.item <> "/approval-diagnostics/" <> request_id
    tool_name = "fixture_<record>"
    body = %{"run" => 1, "runner_session_id" => ctx.session, "tool_name" => tool_name}

    assert response(request("invalid", :put, path, body), 401)
    assert response(request(ctx.person, :put, path, body), 403)

    assert %{"errors" => %{"request_id" => [_]}} =
             ctx.runner
             |> request(:put, ctx.item <> "/approval-diagnostics/invalid", body)
             |> json_response(422)

    assert %{"errors" => %{"tool_name" => [_]}} =
             ctx.runner
             |> request(:put, path, Map.delete(body, "tool_name"))
             |> json_response(422)

    %{"token" => other_runner} =
      resource(ctx.runtime, :post, ctx.item <> "/runner-token", %{"run" => 1})

    assert response(request(other_runner, :put, path, body), 409)
    assert response(request(ctx.runner, :put, path, body), 204) == ""
    assert response(request(ctx.runner, :put, path, body), 204) == ""
    assert response(request(ctx.runner, :put, path, %{body | "tool_name" => "changed"}), 409)

    assert has_element?(
             view,
             "#history",
             "#{tool_name} — the harness offered no answer Matara can give"
           )

    refute has_element?(view, "#open-approval-requests")
    refute has_element?(view, "[aria-label^='Needs you:']")
    assert resource(ctx.person, :get, "/approval-requests?work_order_id=#{ctx.order}") == []
    assert %{"approval_waiting" => false} = resource(ctx.person, :get, ctx.item)
    {:ok, runner_scope} = CrossContext.authenticate_token(ctx.runner)
    assert Evented.approval_revision(runner_scope, ctx.item_id) == {:ok, 0}

    assert [%{"work_item_id" => item_id, "detail" => %{"tool_name" => ^tool_name}}] =
             resource(
               ctx.person,
               :get,
               "/orders/#{ctx.order}/history?kind=approval_untranslatable"
             )

    assert item_id == ctx.item_id

    resource(other_runner, :put, ctx.item <> "/approval-session", %{
      "run" => 1,
      "runner_session_id" => Ecto.UUID.generate(),
      "expected_epoch" => ctx.epoch + 1
    })

    assert response(request(ctx.runner, :put, path, body), 409)
  end

  test "raise requires reject and at least one supported allow", ctx do
    path = ctx.item <> "/approval-requests"

    body = %{
      "run" => 1,
      "runner_session_id" => ctx.session,
      "request_id" => Ecto.UUID.generate(),
      "tool_name" => "fixture_record",
      "title" => "Record a sample"
    }

    for actions <- [
          ["reject"],
          ["allow_once", "allow_for_work_item"],
          ["reject", "native_allow"],
          ["reject", "allow_once", "allow_once"]
        ] do
      assert %{"errors" => %{"offered_actions" => [_]}} =
               ctx.runner
               |> request(:post, path, Map.put(body, "offered_actions", actions))
               |> json_response(422)
    end

    assert resource(ctx.person, :get, "/approval-requests?work_order_id=#{ctx.order}") == []

    assert %{"offered_actions" => ["reject", "allow_for_work_item"]} =
             resource(
               ctx.runner,
               :post,
               path,
               Map.put(body, "offered_actions", [
                 "allow_for_work_item",
                 "reject"
               ])
             )
  end

  test "a waiting approval appears and is answered live alongside an Ask", ctx do
    %{
      conn: conn,
      owner: owner,
      order: order,
      item: item,
      item_id: item_id,
      runner: runner,
      session: session
    } = ctx

    assert {:ok, view, _} = live(log_in_user(conn, owner), ~p"/orders/#{order}")
    refute has_element?(view, "#open-approval-requests")
    refute has_element?(view, "[aria-label^='Needs you:']")

    arguments = %{"text" => "<strong>#{String.duplicate("x", 180)} & end</strong>"}

    body = %{
      "run" => 1,
      "runner_session_id" => session,
      "request_id" => Ecto.UUID.generate(),
      "tool_name" => "fixture_record",
      "title" => "Record a sample",
      "arguments" => arguments,
      "reason" => "This will change the fixture.",
      "offered_actions" => ["allow_once", "reject"]
    }

    %{"id" => id} = resource(runner, :post, item <> "/approval-requests", body)

    selector = "#approval-request-#{id}"
    assert has_element?(view, selector, "build")
    assert has_element?(view, selector, "fixture_record")
    assert has_element?(view, selector, "Record a sample")
    assert has_element?(view, selector, "This will change the fixture.")
    assert has_element?(view, selector <> " pre code", arguments["text"])
    refute has_element?(view, selector <> " pre strong")
    assert has_element?(view, selector <> " button[phx-value-action=allow_once]", "Allow once")
    assert has_element?(view, selector <> " button[phx-value-action=reject]", "Reject")
    refute has_element?(view, selector <> " button[phx-value-action=allow_for_work_item]")
    assert has_element?(view, "[aria-label='Needs you: 1']")
    assert has_element?(view, ".order-facts .order-status", "Waiting for an approval")
    assert has_element?(view, "#work-items .order-status", "waiting for an approval")

    assert has_element?(
             view,
             "#history li",
             "requested approval for Build the feature · fixture_record"
           )

    {:ok, runner_scope} = CrossContext.authenticate_token(runner)

    {:ok, %{id: ask}} =
      Evented.post_ask(runner_scope, item_id, %{"text" => "Which release?"})

    WorkProjections.settle(ctx.projections)

    ask_form = "#answer-ask-#{ask}"
    render_change(form(view, ask_form, %{"answer" => "The latest"}))

    view |> element(selector <> " button[phx-value-action=reject]") |> render_click()

    refute has_element?(view, selector)
    refute has_element?(view, ".order-facts .order-status", "Waiting for an approval")
    refute has_element?(view, "#work-items .order-status", "waiting for an approval")

    assert has_element?(
             view,
             "#history li",
             "#{owner.email} answered an approval request for Build the feature · fixture_record · Reject"
           )

    assert has_element?(view, "[aria-label='Needs you: 1']")
    assert has_element?(view, ask_form <> " textarea", "The latest")

    view |> form(ask_form, %{"answer" => "The latest"}) |> render_submit()
    WorkProjections.settle(ctx.projections)

    refute has_element?(view, "[aria-label^='Needs you:']")
    assert has_element?(view, "#history", "answered an Ask about")

    %{"id" => closed_id} =
      resource(runner, :post, item <> "/approval-requests", %{
        body
        | "request_id" => Ecto.UUID.generate(),
          "tool_name" => "fixture_close"
      })

    resource(runner, :put, item <> "/approval-requests/#{closed_id}/close", %{
      "run" => 1,
      "runner_session_id" => session
    })

    assert has_element?(
             view,
             "#history li",
             "closed an approval request for Build the feature · fixture_close · callback lost"
           )
  end
end
