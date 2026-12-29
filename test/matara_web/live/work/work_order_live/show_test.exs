defmodule MataraWeb.Work.WorkOrderLive.ShowTest do
  use MataraWeb.ConnCase, async: true

  import Ecto.Query, only: [from: 2]
  import Matara.WorkOrderPageFixtures
  import Phoenix.LiveViewTest

  alias Matara.AcceptanceFixtures
  alias Matara.Access.Scope
  alias Matara.CrossContext
  alias Matara.Planning
  alias Matara.Repo
  alias Matara.Timesheets
  alias Matara.Work
  alias Matara.Work.Views

  setup %{conn: conn} do
    ctx = floor_with_stations()
    order = submit(ctx)

    Map.merge(ctx, %{
      conn: log_in_user(conn, ctx.owner),
      order: order,
      worker: worker(ctx, order.root_item_id)
    })
  end

  test "shows the summary of the Work Order", ctx do
    view = open(ctx)

    assert %{
             "title" => "Ship the page",
             "floor" => %{"name" => floor_name, "href" => floor_href},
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

    assert floor_name == ctx.floor.name
    assert floor_href == "/floors/#{ctx.floor.id}"
    assert order(view)["ordersHref"] == "/orders"
    assert order(view)["submission"] =~ "Build the page. · Revision 1 · submitted by"
  end

  test "follows the Work Order live", ctx do
    view = open(ctx)

    commit(ctx.worker, ctx.order.root_item_id)
    spend(ctx.worker, ctx.order.root_item_id, 250_000_000)
    settle(ctx)

    assert %{"step" => %{"current" => "In work"}, "spent" => "$0.25", "percentSpent" => 25} =
             order(view)
  end

  describe "the timeline" do
    test "shows from the first Work Item, before it has a Timesheet", ctx do
      root_id = ctx.order.root_item_id

      assert %{
               "now" => now,
               "items" => [
                 %{
                   "id" => ^root_id,
                   "parentId" => nil,
                   "title" => "Ship the page",
                   "station" => "builder",
                   "createdAt" => created_at,
                   "endedAt" => nil,
                   "turns" => []
                 }
               ]
             } = timeline(open(ctx))

      assert created_at <= now
    end

    test "follows the Work Items live", ctx do
      root_id = ctx.order.root_item_id
      commit(ctx.worker, root_id)
      view = open(ctx)

      child_id = child(ctx.worker, root_id).id
      settle(ctx)

      assert [%{"id" => ^root_id}, %{"id" => ^child_id, "parentId" => ^root_id}] =
               timeline(view)["items"]

      {:ok, _} = act(ctx.customer, root_id, "cancel", %{})
      settle(ctx)

      assert %{"now" => nil, "items" => [%{"endedAt" => root}, %{"endedAt" => child}]} =
               timeline(view)

      assert is_integer(root) and is_integer(child)
    end

    test "shows the Work Parts, what contributes to them, and follows them live", ctx do
      root_id = ctx.order.root_item_id
      commit(ctx.worker, root_id)
      plan(ctx, [%{"key" => "core", "title" => "Prove the core"}])
      view = open(ctx)

      assert [%{"partId" => nil, "parts" => [%{"id" => part_id, "state" => "planned"}]}] =
               timeline(view)["items"]

      {:ok, _} =
        CrossContext.create_child_work_item(ctx.worker, root_id, %{
          "supplier" => "tester",
          "title" => "Check it",
          "request" => "Check the page.",
          "budget_nano" => 100_000_000,
          "work_part" => "core"
        })

      settle(ctx)

      assert [_root, %{"partId" => ^part_id, "parts" => []}] = timeline(view)["items"]

      plan(ctx, [%{"key" => "core", "state" => "cancelled"}])

      assert [%{"parts" => [%{"state" => "cancelled", "startedAt" => at, "endedAt" => at}]}, _] =
               timeline(view)["items"]

      assert is_integer(at)
    end

    test "says what a Work Part spent, and once it ended how long it took", ctx do
      root_id = ctx.order.root_item_id
      commit(ctx.worker, root_id)

      plan(ctx, [
        %{"key" => "core", "title" => "Prove the core"},
        %{"key" => "docs", "title" => "Write it up"}
      ])

      for nano <- [20_000_000, 30_000_000] do
        {:ok, child} =
          CrossContext.create_child_work_item(ctx.worker, root_id, %{
            "supplier" => "tester",
            "title" => "Check it",
            "request" => "Check the page.",
            "budget_nano" => 100_000_000,
            "work_part" => "core"
          })

        settle(ctx)
        child_id = to_string(child.id)
        scope = worker(ctx, child_id)
        commit(scope, child_id)
        spend(scope, child_id, nano)
      end

      view = open(ctx)

      assert [%{"parts" => [%{"detail" => "$0.05"}, %{"detail" => nil}]}, _, _] =
               timeline(view)["items"]

      plan(ctx, [%{"key" => "core", "state" => "done"}])

      assert [%{"parts" => [%{"detail" => "under a minute · $0.05"}, _]}, _, _] =
               timeline(view)["items"]
    end

    test "follows the Timesheets live", ctx do
      settle(ctx)
      timesheet = timesheet(ctx)
      :ok = Timesheets.turn_started(Scope.system(), timesheet, ~U[2026-12-24 10:00:00.000000Z])
      view = open(ctx)

      first = DateTime.to_unix(~U[2026-12-24 10:00:00Z], :millisecond)
      assert turns(view) == [%{"from" => first, "to" => nil}]

      :ok = Timesheets.turn_ended(Scope.system(), timesheet, ~U[2026-12-24 10:01:00.000000Z])

      :ok =
        Timesheets.workbench_wait_started(
          Scope.system(),
          timesheet,
          "full",
          ~U[2026-12-24 10:01:00.000000Z]
        )

      :ok = Timesheets.turn_started(Scope.system(), timesheet, ~U[2026-12-24 10:02:00.000000Z])

      assert turns(view) == [
               %{"from" => first, "to" => first + 60_000},
               %{"from" => first + 120_000, "to" => nil}
             ]
    end

    test "shows a Timesheet created while the page is open", ctx do
      view = open(ctx)
      :ok = Timesheets.turn_started(Scope.system(), timesheet(ctx), DateTime.utc_now())

      assert [%{"to" => nil}] = turns(view)
    end
  end

  describe "the outcome" do
    test "is empty until something is delivered", ctx do
      assert %{"status" => "none", "rejected" => [], "resultSanitizedHtml" => nil} =
               outcome(open(ctx))
    end

    test "keeps a rejected delivery, and shows the accepted one", ctx do
      root_id = ctx.order.root_item_id
      commit(ctx.worker, root_id)
      deliver(ctx.worker, root_id, "First **try**")
      view = open(ctx)

      {:ok, _} = act(ctx.customer, root_id, "reject", %{"reason" => "Add the links"})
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

      deliver(ctx.worker, root_id, "Second try")
      settle(ctx)
      {:ok, _} = act(ctx.customer, root_id, "accept", %{})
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
        act(ctx.customer, ctx.order.root_item_id, "cancel", %{"reason" => "Not needed"})

      settle(ctx)

      assert %{"status" => "cancelled", "cancelReason" => "Not needed"} = outcome(view)
    end
  end

  describe "an ended Work Order" do
    test "keeps the outcome and the request", ctx do
      root_id = ctx.order.root_item_id
      commit(ctx.worker, root_id)
      deliver(ctx.worker, root_id, "All done")
      view = open(ctx)

      {:ok, _} = act(ctx.customer, root_id, "accept", %{})
      settle(ctx)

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
      {:ok, _} = act(ctx.worker, root_id, "push_back", %{"reasons" => "Which **one**?"})
      view = open(ctx)

      assert %{"rounds" => []} = request(view)

      {:ok, _} = act(ctx.customer, root_id, "amend", %{"reply" => "The new one"})
      settle(ctx)
      commit(ctx.worker, root_id)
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
        child(ctx.worker, root_id, %{"request" => "Check **all** of it.<script>x()</script>"})

      {:ok, _} =
        post_ask(ctx.worker, root_id, %{"text" => "Which release?", "wait" => false})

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
               "budget" => "$0.10"
             } = item(view)

      assert id == child.id
      assert request =~ "<strong>all</strong>"
      refute request =~ "<script>"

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

      commit(ctx.worker, root_id)

      blocker_fixture(root_id, %{"detail" => "Station setup failed."})
      settle(ctx)

      assert %{
               "state" => "in_work",
               "blocker" => %{"detail" => "Station setup failed."}
             } = item(view)
    end

    test "shows no Workbench Wait and no time worked before there is any", ctx do
      settle(ctx)

      {:ok, view, _html} =
        live(ctx.conn, ~p"/orders/#{ctx.order.id}?item=#{ctx.order.root_item_id}")

      assert %{"worked" => "not yet", "turns" => 0, "waitedForWorkbench" => nil} = item(view)
    end

    test "shows its Timesheet, and follows it", ctx do
      settle(ctx)
      timesheet = timesheet(ctx)
      system = Scope.system()
      at = &DateTime.shift(~U[2026-12-24 10:00:00.000000Z], second: &1)
      ago = &DateTime.shift(DateTime.utc_now(), second: -&1)

      :ok =
        Timesheets.workbench_wait_started(
          system,
          timesheet,
          "no offer carries isa=arm64",
          at.(0)
        )

      :ok = Timesheets.workbench_wait_ended(system, timesheet, at.(120))
      :ok = Timesheets.turn_started(system, timesheet, at.(120))
      :ok = Timesheets.turn_ended(system, timesheet, at.(300))

      {:ok, _} =
        post_ask(ctx.worker, ctx.order.root_item_id, %{
          "text" => "Which release?",
          "wait" => false
        })

      settle(ctx)

      {:ok, view, _html} =
        live(ctx.conn, ~p"/orders/#{ctx.order.id}?item=#{ctx.order.root_item_id}")

      assert %{
               "worked" => "3 min",
               "turns" => 1,
               "waitedForWorkbench" => "2 min",
               "happenings" => [
                 %{
                   "heading" => "Waited 2 min for a Workbench",
                   "at" => %{"datetime" => "2026-12-24T10:00:00" <> _},
                   "sanitizedHtml" => "<p>No offer carries isa=arm64</p>" <> _
                 },
                 %{"heading" => "builder asked you"}
               ]
             } = item(view)

      assert order(view)["items"]["now"] == nil

      :ok = Timesheets.turn_started(system, timesheet, ago.(120))

      assert %{"worked" => "5 min", "turns" => 2} = item(view)
      assert order(view)["items"]["now"] == "Ship the page"

      :ok = Timesheets.turn_ended(system, timesheet, DateTime.utc_now())

      :ok =
        Timesheets.workbench_wait_started(
          system,
          timesheet,
          "Extensions are not healthy",
          DateTime.utc_now()
        )

      assert %{"happenings" => [_, _, %{"heading" => heading}]} = item(view)
      assert heading == "Waiting for a Workbench for under a minute"
      assert order(view)["items"]["now"] == nil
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

    test "closes the dialog when the budget is unchanged", ctx do
      view = open(ctx)

      render_hook(view, "open_dialog", %{"name" => "budget"})
      render_hook(view, "change_budget", %{"budget" => "1"})

      assert %{"dialog" => nil, "error" => nil} = props(view)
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

      {:ok, _} = act(ctx.customer, ctx.order.root_item_id, "cancel", %{})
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

  describe "a Work Order that disappears while the page is open" do
    @describetag :capture_log

    setup ctx do
      Process.flag(:trap_exit, true)
      view = open(ctx)
      %{view: view, monitor: Process.monitor(view.pid)}
    end

    test "ends on the not found page at the next refresh", ctx do
      remove_order(ctx)
      send(ctx.view.pid, :tick)

      assert_crashed_on_not_found(ctx)
    end

    test "ends on the not found page when cancelled", ctx do
      remove_order(ctx)
      catch_exit(render_hook(ctx.view, "cancel_work_order", %{"reason" => ""}))

      assert_crashed_on_not_found(ctx)
    end
  end

  test "answers not found for an unknown Work Order", ctx do
    missing = Matara.Ids.new_work_order_id()
    assert_error_sent 404, fn -> get(ctx.conn, ~p"/orders/#{missing}") end
  end

  test "answers a bad request for a malformed Work Order id", ctx do
    assert_error_sent 400, fn -> get(ctx.conn, ~p"/orders/nonsense") end
  end

  test "a visitor is sent to log in", ctx do
    assert {:error, {:redirect, %{to: "/users/log-in"}}} =
             live(build_conn(), ~p"/orders/#{ctx.order.id}")
  end

  defp remove_order(ctx),
    do: Repo.delete_all(from(o in Views.WorkOrder, where: o.id == ^ctx.order.id))

  defp assert_crashed_on_not_found(ctx) do
    monitor = ctx.monitor
    assert_receive {:DOWN, ^monitor, :process, _pid, {_exception, _stack}}
    assert_error_sent 404, fn -> get(ctx.conn, ~p"/orders/#{ctx.order.id}") end
  end

  defp open(ctx) do
    settle(ctx)
    {:ok, view, _html} = live(ctx.conn, ~p"/orders/#{ctx.order.id}")
    view
  end

  defp props(view), do: LiveSvelte.Test.get_svelte(view, name: "OrderSummary").props

  defp order(view), do: props(view)["order"]

  defp timeline(view), do: props(view)["timeline"]

  defp plan(ctx, parts) do
    settle(ctx)
    {:ok, _} = Planning.upsert_work_plan(ctx.worker, root(ctx), %{"parts" => parts})
  end

  defp turns(view) do
    assert %{"items" => [%{"turns" => turns}]} = timeline(view)
    turns
  end

  defp timesheet(ctx) do
    {:ok, timesheet} = Timesheets.create_timesheet(Scope.system(), root(ctx))
    timesheet
  end

  defp item(view), do: props(view)["item"]

  defp outcome(view), do: props(view)["outcome"]

  defp request(view), do: props(view)["request"]

  defp spend_after_commit(ctx, nano) do
    commit(ctx.worker, ctx.order.root_item_id)
    spend(ctx.worker, ctx.order.root_item_id, nano)
  end

  defp root(ctx), do: Work.get_work_order!(ctx.customer, ctx.order.id).root_work_item

  defp budget(ctx), do: root(ctx).budget_nano
  defp state(ctx), do: root(ctx).state
end
