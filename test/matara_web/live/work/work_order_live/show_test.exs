defmodule MataraWeb.Work.WorkOrderLive.ShowTest do
  use MataraWeb.ConnCase, async: false

  import Matara.WorkOrderPageFixtures
  import Phoenix.LiveViewTest

  alias Matara.AcceptanceFixtures
  alias Matara.Access.Scope
  alias Matara.Repo
  alias Matara.Runtime
  alias Matara.Work
  alias Matara.Work.Projections
  alias Matara.WorkSubscribers

  setup %{conn: conn} do
    ctx = floor_with_stations()
    order = submit(ctx)

    Map.merge(ctx, %{
      conn: log_in_user(conn, ctx.owner),
      order: order,
      runner: runner(ctx, order.root_item_id)
    })
  end

  test "shows the summary of the Work Order", ctx do
    view = open(ctx)

    assert %{
             "title" => "Ship the page",
             "floor" => %{"name" => "Page Floor", "href" => floor_href},
             "step" => %{"current" => "Submitted", "next" => "Committed", "number" => 1},
             "state" => %{
               "label" => "Submitted for",
               "duration" => "under a minute",
               "ended" => nil
             },
             "submitted" => %{"label" => "Just now", "exact" => _, "datetime" => _},
             "spent" => "$0.00",
             "budget" => "$1.00",
             "percentSpent" => 0,
             "overBudget" => false,
             "items" => %{"done" => 0, "total" => 1, "now" => nil},
             "actionable" => true
           } = order(view)

    assert floor_href == "/floors/#{ctx.floor.id}"
    assert order(view)["ordersHref"] == "/orders"
    assert order(view)["submission"] =~ "Build the page. · Revision 1 · submitted by"
  end

  test "follows the Work Order live", ctx do
    view = open(ctx)

    commit(ctx.runner, ctx.order.root_item_id)
    spend(ctx.runner, ctx.order.root_item_id, 250_000_000)
    settle(ctx)

    assert %{"step" => %{"current" => "In work"}, "spent" => "$0.25", "percentSpent" => 25} =
             order(view)
  end

  describe "the timeline" do
    test "is left out until something ran", ctx do
      assert props(open(ctx))["timeline"] == nil
    end

    test "follows the Work Order live", ctx do
      view = open(ctx)
      root_id = ctx.order.root_item_id

      commit(ctx.runner, root_id)
      work(ctx, ctx.runner, root_id)
      settle(ctx)

      assert %{
               "now" => now,
               "rootStates" => [%{"state" => "in_handoff"}, %{"state" => "in_work", "to" => nil}],
               "items" => [%{"root" => true, "working" => [_], "inWork" => [_], "blocks" => []}]
             } = timeline(view)

      assert is_integer(now)

      child = child(ctx.runner, root_id)
      child_runner = runner(ctx, child.id)
      commit(child_runner, child.id)
      work(ctx, child_runner, child.id)

      {:ok, _} =
        Runtime.report_session(Scope.system(), child.id, %{
          "status" => "gave_up",
          "run" => 1,
          "reason" => "Station setup failed (exit status 7)."
        })

      settle(ctx)

      assert %{"items" => [%{"id" => ^root_id}, item]} = timeline(view)

      assert %{
               "title" => "Check it",
               "station" => "tester",
               "root" => false,
               "blocked" => true,
               "blocks" => [%{"to" => nil}],
               "blockedAt" => blocked_at
             } = item

      assert is_integer(blocked_at)

      {:ok, _} = Work.act(ctx.customer, root_id, "cancel", %{})
      settle(ctx)

      assert %{"now" => nil, "items" => [%{"endedAt" => ended_at} | _]} = timeline(view)
      assert is_integer(ended_at)
    end

    test "shows a pause as time that waits for you", ctx do
      commit(ctx.runner, ctx.order.root_item_id)
      work(ctx, ctx.runner, ctx.order.root_item_id)
      spend(ctx.runner, ctx.order.root_item_id, 1_010_000_000)

      assert %{"items" => [%{"pausedAt" => paused_at, "needsYou" => [%{"to" => nil}]}]} =
               timeline(open(ctx))

      assert is_integer(paused_at)
    end
  end

  describe "what needs you" do
    test "is empty when nothing waits", ctx do
      assert %{
               "asks" => [],
               "outOfBudget" => nil,
               "delivery" => nil,
               "pushedBack" => nil
             } = needs_you(open(ctx))
    end

    test "shows an open Ask live, with its markdown rendered", ctx do
      root_id = ctx.order.root_item_id
      commit(ctx.runner, root_id)
      view = open(ctx)

      {:ok, _} =
        post_ask(ctx.runner, root_id, %{"text" => "Which **release**?", "wait" => true})

      settle(ctx)

      assert %{
               "asks" => [
                 %{
                   "station" => "builder",
                   "textSanitizedHtml" => text,
                   "stoppedTitle" => "Ship the page",
                   "asked" => %{"datetime" => _}
                 }
               ]
             } = needs_you(view)

      assert text =~ "<strong>release</strong>"
    end

    test "shows that the budget is spent", ctx do
      spend_after_commit(ctx, 1_010_000_000)

      assert %{
               "outOfBudget" => %{
                 "spent" => "$1.01",
                 "budget" => "$1.00",
                 "stopped" => ["builder"],
                 "paused" => %{"datetime" => _}
               }
             } = needs_you(open(ctx))
    end

    test "shows a delivery, and leaves its result to the outcome", ctx do
      root_id = ctx.order.root_item_id
      commit(ctx.runner, root_id)

      {:ok, _} =
        Work.act(ctx.runner, root_id, "return", %{
          "result" => "# Done",
          "attachments" => [%{"label" => "Notes", "url" => "https://example.com/notes"}]
        })

      view = open(ctx)

      assert %{"delivery" => %{"station" => "builder", "attempt" => 1}} = needs_you(view)

      assert %{
               "status" => "delivered",
               "attempt" => 1,
               "delivered" => %{"datetime" => _},
               "resultSanitizedHtml" => "<h3>Done</h3>" <> _,
               "attachments" => [%{"label" => "Notes", "href" => "https://example.com/notes"}]
             } = outcome(view)
    end

    test "shows what was pushed back", ctx do
      {:ok, _} =
        Work.act(ctx.runner, ctx.order.root_item_id, "push_back", %{"reasons" => "Which one?"})

      assert %{
               "pushedBack" => %{
                 "station" => "builder",
                 "round" => 1,
                 "textSanitizedHtml" => "<p>Which one?</p>" <> _
               }
             } = needs_you(open(ctx))
    end

    test "is left out for someone who may only look", ctx do
      conn = log_in_user(build_conn(), AcceptanceFixtures.user(:viewer))
      spend_after_commit(ctx, 1_010_000_000)
      settle(ctx)

      {:ok, view, _html} = live(conn, ~p"/orders/#{ctx.order.id}")

      assert props(view)["needsYou"] == nil
    end

    test "is left out once the Work Order has ended", ctx do
      view = open(ctx)

      {:ok, _} = Work.act(ctx.customer, ctx.order.root_item_id, "cancel", %{})
      settle(ctx)

      assert needs_you(view) == nil
    end
  end

  describe "the outcome" do
    test "is empty until something is delivered", ctx do
      assert %{"status" => "none", "rejected" => [], "resultSanitizedHtml" => nil} =
               outcome(open(ctx))
    end

    test "keeps a rejected delivery, and shows the accepted one", ctx do
      root_id = ctx.order.root_item_id
      commit(ctx.runner, root_id)
      deliver(ctx.runner, root_id, "First **try**")
      view = open(ctx)

      render_hook(view, "reject_delivery", %{"reason" => "Add the links"})
      settle(ctx)

      assert %{
               "status" => "none",
               "rejected" => [
                 %{
                   "attempt" => 1,
                   "delivered" => %{"datetime" => _},
                   "decided" => %{"datetime" => _},
                   "resultSanitizedHtml" => first,
                   "reason" => "Add the links"
                 }
               ]
             } = outcome(view)

      assert first =~ "<strong>try</strong>"

      deliver(ctx.runner, root_id, "Second try")
      settle(ctx)
      render_hook(view, "accept_delivery", %{})
      settle(ctx)

      assert %{
               "status" => "accepted",
               "attempt" => 2,
               "decided" => %{"datetime" => _},
               "resultSanitizedHtml" => "<p>Second try</p>" <> _,
               "rejected" => [%{"attempt" => 1}]
             } = outcome(view)
    end

    test "says why it was cancelled", ctx do
      view = open(ctx)

      {:ok, _} =
        Work.act(ctx.customer, ctx.order.root_item_id, "cancel", %{"reason" => "Not needed"})

      settle(ctx)

      assert %{"status" => "cancelled", "cancelReason" => "Not needed"} = outcome(view)
    end
  end

  describe "an ended Work Order" do
    test "keeps the outcome and the request, with nothing left that needs you", ctx do
      root_id = ctx.order.root_item_id
      commit(ctx.runner, root_id)
      deliver(ctx.runner, root_id, "All done")
      view = open(ctx)

      render_hook(view, "accept_delivery", %{})
      settle(ctx)

      assert needs_you(view) == nil

      assert %{"status" => "accepted", "resultSanitizedHtml" => "<p>All done</p>" <> _} =
               outcome(view)

      assert %{"requestSanitizedHtml" => "<p>Build the page.</p>" <> _} = request(view)
    end
  end

  describe "the request" do
    test "is rendered from markdown, with no understanding or rounds yet", ctx do
      assert %{
               "requestSanitizedHtml" => "<p>Build the page.</p>" <> _,
               "understandingSanitizedHtml" => nil,
               "rounds" => []
             } = request(open(ctx))
    end

    test "shows the understanding and the earlier rounds", ctx do
      root_id = ctx.order.root_item_id
      {:ok, _} = Work.act(ctx.runner, root_id, "push_back", %{"reasons" => "Which **one**?"})
      view = open(ctx)

      assert %{"rounds" => []} = request(view)

      render_hook(view, "amend_request", %{"reply" => "The new one"})
      settle(ctx)
      commit(ctx.runner, root_id)
      settle(ctx)

      assert %{
               "understandingSanitizedHtml" => "<p>Ready</p>" <> _,
               "rounds" => [
                 %{
                   "round" => 1,
                   "pushed" => %{"datetime" => _},
                   "textSanitizedHtml" => asked,
                   "replied" => %{"datetime" => _},
                   "replySanitizedHtml" => "<p>The new one</p>" <> _
                 }
               ]
             } = request(view)

      assert asked =~ "<strong>one</strong>"
    end
  end

  describe "answering an Ask" do
    setup ctx do
      WorkSubscribers.start_named(Projections.Asks.projection())
      commit(ctx.runner, ctx.order.root_item_id)

      {:ok, ask} =
        post_ask(ctx.runner, ctx.order.root_item_id, %{
          "text" => "Which release?",
          "wait" => true
        })

      %{ask_id: to_string(ask.id)}
    end

    test "is not offered to a member who is not asked", ctx do
      member = log_in_user(build_conn(), AcceptanceFixtures.user(:member))

      assert %{"asks" => [_]} = needs_you(open(ctx))
      assert %{"asks" => []} = needs_you(open(%{ctx | conn: member}))
    end

    test "sends the answer and keeps it on the card until something else changes", ctx do
      view = open(ctx)

      render_hook(view, "answer_ask", %{"ask_id" => ctx.ask_id, "answer" => "The **next** one"})

      assert %{"asks" => [%{"answerSanitizedHtml" => answer, "error" => nil}]} = needs_you(view)
      assert answer =~ "<strong>next</strong>"
      assert {:ok, %{data: [%{answer_text: %{body: "The **next** one"}}]}} = asks(ctx)

      settle(ctx)
      send(view.pid, :tick)
      render(view)

      assert %{"asks" => [%{"answerSanitizedHtml" => ^answer}]} = needs_you(view)

      child(ctx.runner, ctx.order.root_item_id)
      settle(ctx)

      assert %{"asks" => []} = needs_you(view)
    end

    test "refuses a blank answer, until it is edited", ctx do
      view = open(ctx)

      render_hook(view, "answer_ask", %{"ask_id" => ctx.ask_id, "answer" => "  "})

      assert %{"asks" => [%{"error" => "Write an answer before sending it."}]} = needs_you(view)

      render_hook(view, "clear_ask_error", %{"ask_id" => ctx.ask_id})

      assert %{"asks" => [%{"error" => nil, "answerSanitizedHtml" => nil}]} = needs_you(view)
    end

    test "says so on the card when the Ask was answered elsewhere", ctx do
      view = open(ctx)
      {:ok, _, _version} = Work.answer_ask(ctx.customer, ctx.ask_id, %{"answer" => "Already"})

      render_hook(view, "answer_ask", %{"ask_id" => ctx.ask_id, "answer" => "Mine"})

      assert %{"asks" => [%{"error" => "The answer could not be sent. Please try again."}]} =
               needs_you(view)

      settle(ctx)
      send(view.pid, :tick)
      render(view)

      assert %{"asks" => []} = needs_you(view)
      assert {:ok, %{data: [%{answer_text: %{body: "Already"}}]}} = asks(ctx)
    end

    test "sends one answer when it is sent twice", ctx do
      view = open(ctx)

      render_hook(view, "answer_ask", %{"ask_id" => ctx.ask_id, "answer" => "First"})
      assert_reply view, %{sent: true}

      render_hook(view, "answer_ask", %{"ask_id" => ctx.ask_id, "answer" => "Second"})
      assert_reply view, %{sent: true}

      assert %{"asks" => [%{"error" => nil}]} = needs_you(view)
      assert {:ok, %{data: [%{answer_text: %{body: "First"}}]}} = asks(ctx)
    end

    test "is refused once the Work Order has ended", ctx do
      view = open(ctx)
      {:ok, _} = Work.act(ctx.customer, ctx.order.root_item_id, "cancel", %{})

      render_hook(view, "answer_ask", %{"ask_id" => ctx.ask_id, "answer" => "Mine"})

      assert_reply view, %{sent: false}
      assert {:ok, %{data: [%{answer_text: nil}]}} = asks(ctx)
    end

    test "is refused to someone who may only look", ctx do
      conn = log_in_user(build_conn(), AcceptanceFixtures.user(:viewer))
      settle(ctx)
      {:ok, view, _html} = live(conn, ~p"/orders/#{ctx.order.id}")

      render_hook(view, "answer_ask", %{"ask_id" => ctx.ask_id, "answer" => "Mine"})

      assert {:ok, %{data: [%{answer_text: nil}]}} = asks(ctx)
    end
  end

  describe "reviewing a delivery" do
    setup ctx do
      commit(ctx.runner, ctx.order.root_item_id)
      deliver(ctx.runner, ctx.order.root_item_id)
      :ok
    end

    test "accepting ends the Work Order", ctx do
      view = open(ctx)
      assert %{"delivery" => %{"acceptError" => nil, "rejectError" => nil}} = needs_you(view)

      render_hook(view, "accept_delivery", %{})
      settle(ctx)

      assert state(ctx) == "accepted"
      assert needs_you(view) == nil
    end

    test "rejecting sends it back with the reason", ctx do
      view = open(ctx)

      render_hook(view, "reject_delivery", %{"reason" => "Add the links"})
      settle(ctx)

      assert state(ctx) == "in_work"
      assert %{"delivery" => nil} = needs_you(view)
    end

    test "refuses a rejection without a reason, until it is edited", ctx do
      view = open(ctx)

      render_hook(view, "reject_delivery", %{"reason" => " "})

      assert %{"delivery" => %{"rejectError" => "Say what should change before rejecting it."}} =
               needs_you(view)

      render_hook(view, "clear_reject_error", %{})

      assert %{"delivery" => %{"rejectError" => nil}} = needs_you(view)
      assert state(ctx) == "in_review"
    end

    test "sends nothing when the delivery was already decided", ctx do
      view = open(ctx)

      {:ok, _} = Work.act(ctx.customer, ctx.order.root_item_id, "reject", %{"reason" => "No"})
      settle(ctx)

      render_hook(view, "accept_delivery", %{})

      assert_reply view, %{sent: false}
      assert state(ctx) == "in_work"
      assert %{"delivery" => nil} = needs_you(view)
    end

    test "says so on the card when it was decided while still on screen", ctx do
      view = open(ctx)
      {:ok, _} = Work.act(ctx.customer, ctx.order.root_item_id, "reject", %{"reason" => "No"})

      render_hook(view, "accept_delivery", %{})

      assert %{"delivery" => %{"acceptError" => "That could not be sent. Please try again."}} =
               needs_you(view)

      assert state(ctx) == "in_work"
    end

    test "does not carry an error over to the next attempt", ctx do
      view = open(ctx)

      render_hook(view, "reject_delivery", %{"reason" => " "})
      assert %{"delivery" => %{"rejectError" => "Say what" <> _}} = needs_you(view)

      {:ok, _} = Work.act(ctx.customer, ctx.order.root_item_id, "reject", %{"reason" => "No"})
      settle(ctx)
      deliver(ctx.runner, ctx.order.root_item_id)
      settle(ctx)

      assert %{"delivery" => %{"attempt" => 2, "rejectError" => nil, "acceptError" => nil}} =
               needs_you(view)
    end

    test "is refused once the Work Order has been cancelled", ctx do
      view = open(ctx)
      {:ok, _} = Work.act(ctx.customer, ctx.order.root_item_id, "cancel", %{})

      render_hook(view, "accept_delivery", %{})
      assert_reply view, %{sent: false}
      render_hook(view, "reject_delivery", %{"reason" => "Too late"})
      assert_reply view, %{sent: false}
      settle(ctx)

      assert state(ctx) == "cancelled"
      assert needs_you(view) == nil
    end

    test "leaves no error behind when a rejection is sent twice", ctx do
      view = open(ctx)

      render_hook(view, "reject_delivery", %{"reason" => "Add the links"})
      assert_reply view, %{sent: true}

      render_hook(view, "reject_delivery", %{"reason" => "Add the links"})
      assert_reply view, %{sent: false}

      settle(ctx)
      deliver(ctx.runner, ctx.order.root_item_id)
      settle(ctx)

      assert %{"delivery" => %{"attempt" => 2, "rejectError" => nil}} = needs_you(view)
    end

    test "is refused to someone who may only look", ctx do
      conn = log_in_user(build_conn(), AcceptanceFixtures.user(:viewer))
      settle(ctx)
      {:ok, view, _html} = live(conn, ~p"/orders/#{ctx.order.id}")

      render_hook(view, "accept_delivery", %{})
      render_hook(view, "reject_delivery", %{"reason" => "No"})

      assert state(ctx) == "in_review"
    end
  end

  describe "amending a pushed-back request" do
    setup ctx do
      {:ok, _} =
        Work.act(ctx.runner, ctx.order.root_item_id, "push_back", %{"reasons" => "Which one?"})

      :ok
    end

    test "sends the reply back to the Floor", ctx do
      view = open(ctx)

      assert %{
               "pushedBack" => %{
                 "title" => "Ship the page",
                 "request" => "Build the page.",
                 "error" => nil
               }
             } = needs_you(view)

      render_hook(view, "amend_request", %{"reply" => "The new one"})
      assert_reply view, %{sent: true}
      settle(ctx)

      assert state(ctx) == "in_handoff"
      assert %{"pushedBack" => nil} = needs_you(view)
      assert root(ctx).title == "Ship the page"
    end

    test "changes the title and request when they were edited", ctx do
      view = open(ctx)

      render_hook(view, "amend_request", %{
        "reply" => "Better now",
        "title" => "Ship the new page",
        "request" => "   "
      })

      settle(ctx)

      assert root(ctx).title == "Ship the new page"
      assert {:ok, %{data: [item]}} = Work.list_work_items(ctx.customer, ctx.order.id, %{})
      assert item.request_text.body == "Build the page."
    end

    test "refuses a blank reply, until it is edited", ctx do
      view = open(ctx)

      render_hook(view, "amend_request", %{"reply" => " "})

      assert %{"pushedBack" => %{"error" => "Write a reply before sending it back."}} =
               needs_you(view)

      render_hook(view, "clear_amend_error", %{})

      assert %{"pushedBack" => %{"error" => nil}} = needs_you(view)
      assert state(ctx) == "pushed_back"
    end

    test "says so on the card when it was amended elsewhere while still on screen", ctx do
      view = open(ctx)

      {:ok, _} =
        Work.act(ctx.customer, ctx.order.root_item_id, "amend", %{"reply" => "Already"})

      render_hook(view, "amend_request", %{"reply" => "Mine"})

      assert %{"pushedBack" => %{"error" => "That could not be sent. Please try again."}} =
               needs_you(view)
    end

    test "does not carry an error over to the next round", ctx do
      view = open(ctx)

      render_hook(view, "amend_request", %{"reply" => " "})
      assert %{"pushedBack" => %{"error" => "Write a reply" <> _}} = needs_you(view)

      {:ok, _} = Work.act(ctx.customer, ctx.order.root_item_id, "amend", %{"reply" => "Done"})
      settle(ctx)

      {:ok, _} =
        Work.act(ctx.runner, ctx.order.root_item_id, "push_back", %{"reasons" => "Still?"})

      settle(ctx)

      assert %{"pushedBack" => %{"round" => 2, "error" => nil}} = needs_you(view)
    end

    test "is refused once the Work Order has been cancelled", ctx do
      view = open(ctx)
      {:ok, _} = Work.act(ctx.customer, ctx.order.root_item_id, "cancel", %{})

      render_hook(view, "amend_request", %{"reply" => "Too late"})
      assert_reply view, %{sent: false}
      settle(ctx)

      assert state(ctx) == "cancelled"
      assert needs_you(view) == nil
    end

    test "leaves no error behind when it is sent twice", ctx do
      view = open(ctx)

      render_hook(view, "amend_request", %{"reply" => "Once"})
      assert_reply view, %{sent: true}

      render_hook(view, "amend_request", %{"reply" => "Twice"})
      assert_reply view, %{sent: false}
      settle(ctx)

      {:ok, _} =
        Work.act(ctx.runner, ctx.order.root_item_id, "push_back", %{"reasons" => "Still?"})

      settle(ctx)

      assert %{"pushedBack" => %{"round" => 2, "error" => nil}} = needs_you(view)
    end

    test "is refused to someone who may only look", ctx do
      conn = log_in_user(build_conn(), AcceptanceFixtures.user(:viewer))
      settle(ctx)
      {:ok, view, _html} = live(conn, ~p"/orders/#{ctx.order.id}")

      render_hook(view, "amend_request", %{"reply" => "Mine"})

      assert state(ctx) == "pushed_back"
    end
  end

  describe "the Work Item drawer" do
    test "is closed until the URL names a Work Item of this Work Order", ctx do
      assert props(open(ctx))["item"] == nil

      {:ok, view, _html} = live(ctx.conn, ~p"/orders/#{ctx.order.id}?item=wi_unknown")
      assert props(view)["item"] == nil
    end

    test "stays closed for a Work Item of another Work Order", ctx do
      other = submit(ctx, %{"title" => "Another order"})
      settle(ctx)

      {:ok, view, _html} =
        live(ctx.conn, ~p"/orders/#{ctx.order.id}?item=#{other.root_item_id}")

      assert props(view)["item"] == nil
    end

    test "shows the Work Item the URL names, with its markdown rendered", ctx do
      root_id = ctx.order.root_item_id

      child =
        child(ctx.runner, root_id, %{"request" => "Check **all** of it.<script>x()</script>"})

      {:ok, _} =
        post_ask(ctx.runner, root_id, %{"text" => "Which release?", "wait" => false})

      view = open(ctx)
      render_patch(view, ~p"/orders/#{ctx.order.id}?item=#{child.id}")

      assert %{
               "id" => id,
               "title" => "Check it",
               "station" => "tester",
               "state" => "in_handoff",
               "blocker" => nil,
               "requestSanitizedHtml" => request,
               "resultSanitizedHtml" => nil,
               "budget" => "$0.10",
               "transcriptHref" => transcript
             } = item(view)

      assert id == child.id
      assert request =~ "<strong>all</strong>"
      refute request =~ "<script>"
      assert transcript == "/items/#{child.id}/transcript"

      render_patch(view, ~p"/orders/#{ctx.order.id}?item=#{root_id}")

      assert %{
               "happenings" => [
                 %{
                   "heading" => "builder asked you",
                   "sanitizedHtml" => "<p>Which release?</p>" <> _,
                   "at" => %{"datetime" => _}
                 }
               ]
             } = item(view)

      render_patch(view, ~p"/orders/#{ctx.order.id}")
      assert item(view) == nil
    end

    test "follows the Work Item live", ctx do
      root_id = ctx.order.root_item_id
      settle(ctx)
      {:ok, view, _html} = live(ctx.conn, ~p"/orders/#{ctx.order.id}?item=#{root_id}")
      assert %{"state" => "in_handoff", "blocker" => nil} = item(view)

      commit(ctx.runner, root_id)
      work(ctx, ctx.runner, root_id)

      {:ok, _} =
        Runtime.report_session(Scope.system(), root_id, %{
          "status" => "gave_up",
          "run" => 1,
          "reason" => "Station setup failed."
        })

      settle(ctx)

      assert %{
               "state" => "in_work",
               "blocker" => %{"reason" => "gave up", "detail" => "Station setup failed."}
             } = item(view)
    end

    test "opens for someone who may only look", ctx do
      conn = log_in_user(build_conn(), AcceptanceFixtures.user(:viewer))
      settle(ctx)

      {:ok, view, _html} =
        live(conn, ~p"/orders/#{ctx.order.id}?item=#{ctx.order.root_item_id}")

      assert %{"title" => "Ship the page"} = item(view)
    end
  end

  describe "changing the budget" do
    test "refuses a budget that is not above the spend, until it is edited", ctx do
      spend_after_commit(ctx, 300_000_000)
      view = open(ctx)

      render_hook(view, "open_dialog", %{"name" => "budget"})
      assert %{"dialog" => "budget", "error" => nil} = props(view)

      render_hook(view, "change_budget", %{"budget" => "0.30"})
      assert props(view)["error"] =~ "must be above $0.30"

      render_hook(view, "clear_error", %{})
      assert %{"dialog" => "budget", "error" => nil} = props(view)

      render_hook(view, "change_budget", %{"budget" => "many"})
      assert props(view)["error"]
      assert budget(ctx) == 1_000_000_000
    end

    test "sets the new budget and closes the dialog", ctx do
      view = open(ctx)

      render_hook(view, "open_dialog", %{"name" => "budget"})
      render_hook(view, "change_budget", %{"budget" => "5"})
      settle(ctx)

      assert budget(ctx) == 5_000_000_000
      assert %{"dialog" => nil, "order" => %{"budget" => "$5.00"}} = props(view)
    end

    test "resumes a Work Order that is out of budget", ctx do
      spend_after_commit(ctx, 1_010_000_000)
      view = open(ctx)
      assert %{"overBudget" => true, "actionable" => true} = order(view)

      render_hook(view, "open_dialog", %{"name" => "budget"})
      render_hook(view, "change_budget", %{"budget" => "5"})
      settle(ctx)

      assert %{"overBudget" => false, "budget" => "$5.00"} = order(view)
    end
  end

  describe "cancelling" do
    test "can be kept away", ctx do
      view = open(ctx)

      render_hook(view, "open_dialog", %{"name" => "cancel"})
      assert props(view)["dialog"] == "cancel"

      render_hook(view, "close_dialog", %{})
      assert props(view)["dialog"] == nil
      assert state(ctx) == "in_handoff"
    end

    test "ends the Work Order and takes the actions away", ctx do
      view = open(ctx)

      render_hook(view, "open_dialog", %{"name" => "cancel"})
      render_hook(view, "cancel_work_order", %{"reason" => "Not needed"})
      settle(ctx)

      assert state(ctx) == "cancelled"
      assert %{"dialog" => nil} = props(view)
      assert %{"actionable" => false, "step" => %{"current" => "Cancelled"}} = order(view)

      render_hook(view, "open_dialog", %{"name" => "cancel"})
      render_hook(view, "open_dialog", %{"name" => "budget"})
      assert props(view)["dialog"] == nil
    end
  end

  for name <- ["cancel", "budget"] do
    test "closes the #{name} dialog when the Work Order ends elsewhere", ctx do
      view = open(ctx)

      render_hook(view, "open_dialog", %{"name" => unquote(name)})
      assert props(view)["dialog"] == unquote(name)

      {:ok, _} = Work.act(ctx.customer, ctx.order.root_item_id, "cancel", %{})
      settle(ctx)

      assert %{"dialog" => nil, "error" => nil, "order" => order} = props(view)
      assert %{"actionable" => false, "state" => %{"ended" => %{"datetime" => _}}} = order
    end
  end

  test "someone who may only look has no actions, and is refused", ctx do
    conn = log_in_user(build_conn(), AcceptanceFixtures.user(:viewer))
    settle(ctx)
    {:ok, view, _html} = live(conn, ~p"/orders/#{ctx.order.id}")

    refute order(view)["actionable"]

    render_hook(view, "open_dialog", %{"name" => "cancel"})
    assert props(view)["dialog"] == nil

    render_hook(view, "cancel_work_order", %{"reason" => ""})

    assert LiveSvelte.Test.get_svelte(view, name: "PageNotices").props["flash"]["error"] =~
             "you cannot act on it"

    assert state(ctx) == "in_handoff"
  end

  test "a role lowered while the page is open takes effect on the next event", ctx do
    view = open(ctx)
    assert order(view)["actionable"]

    ctx.owner |> Ecto.Changeset.change(role: :viewer) |> Repo.update!()
    render_hook(view, "open_dialog", %{"name" => "cancel"})

    assert props(view)["dialog"] == nil
    refute order(view)["actionable"]
    assert state(ctx) == "in_handoff"
  end

  test "answers not found for an unknown Work Order", ctx do
    assert_error_sent 404, fn -> get(ctx.conn, ~p"/orders/not-a-work-order") end
  end

  test "a visitor is sent to log in", ctx do
    assert {:error, {:redirect, %{to: "/users/log-in"}}} =
             live(build_conn(), ~p"/orders/#{ctx.order.id}")
  end

  defp open(ctx) do
    settle(ctx)
    {:ok, view, _html} = live(ctx.conn, ~p"/orders/#{ctx.order.id}")
    view
  end

  defp props(view), do: LiveSvelte.Test.get_svelte(view, name: "OrderSummary").props

  defp order(view), do: props(view)["order"]

  defp timeline(view), do: props(view)["timeline"]

  defp item(view), do: props(view)["item"]

  defp needs_you(view), do: props(view)["needsYou"]

  defp outcome(view), do: props(view)["outcome"]

  defp request(view), do: props(view)["request"]

  defp asks(ctx), do: Work.list_asks(ctx.customer, ctx.order.id, %{})

  defp spend_after_commit(ctx, nano) do
    commit(ctx.runner, ctx.order.root_item_id)
    spend(ctx.runner, ctx.order.root_item_id, nano)
  end

  defp root(ctx), do: Work.get_work_order!(ctx.customer, ctx.order.id).root_work_item

  defp budget(ctx), do: root(ctx).budget_nano
  defp state(ctx), do: root(ctx).state
end
