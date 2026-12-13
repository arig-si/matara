defmodule MataraWeb.Volt.ServerRenderTest do
  use ExUnit.Case, async: false

  alias MataraWeb.Volt.SSR

  test "a tooltip's content is left out until the browser can hide it" do
    moment = %{
      datetime: "2026-03-10T12:00:00Z",
      label: "Just now",
      exact: "2026-03-10 12:00:00 UTC"
    }

    floor = %{
      id: "f1",
      href: "/dev/floors/f1",
      name: "Pond",
      defaultRevision: 1,
      revisions: 1,
      stations: 0,
      open: 0,
      needsYou: 0,
      lastSubmitted: moment
    }

    html = SSR.render("Floors", %{floors: [floor], more: false}, %{})["html"]

    assert html =~ "Just now"
    refute html =~ "tooltip-content"
  end

  test "the Work Order timeline has a row per Work Item and folds idle time" do
    start = DateTime.to_unix(~U[2026-12-02 10:00:00Z], :millisecond)
    minute = fn minutes -> start + minutes * 60_000 end

    item = fn attrs ->
      Map.merge(
        %{
          station: nil,
          root: false,
          blocked: false,
          startedAt: start,
          endedAt: nil,
          pausedAt: nil,
          blockedAt: nil,
          inWork: nil,
          working: [],
          needsYou: [],
          blocks: []
        },
        attrs
      )
    end

    timeline = %{
      startedAt: start,
      now: minute.(65),
      rootStates: [
        %{state: "in_work", from: start, to: minute.(5)},
        %{state: "paused", from: minute.(5), to: nil}
      ],
      items: [
        item.(%{
          id: "root",
          title: "Ship it",
          station: "builder",
          root: true,
          pausedAt: minute.(5),
          inWork: [%{from: start, to: minute.(5)}]
        }),
        item.(%{
          id: "child",
          title: "Check it",
          station: "tester",
          blocked: true,
          blockedAt: minute.(2),
          blocks: [%{from: minute.(2), to: minute.(5)}]
        }),
        item.(%{
          id: "late",
          title: "Retry it",
          station: "tester",
          inWork: [%{from: minute.(60), to: nil}],
          working: [%{from: minute.(60), to: nil}]
        })
      ]
    }

    order = %{
      title: "Ship it",
      floor: %{name: "Pond", href: "/dev/floors/f1"},
      submission: "Revision 1",
      submitted: %{datetime: "2026-12-02T10:00:00Z", label: "Just now", exact: "Dec 2"},
      step: %{current: "In work", next: "Delivered", number: 3, total: 5},
      state: %{label: "In work for", duration: "1 h", ended: nil, note: nil},
      spent: "$0.00",
      budget: "$1.00",
      percentSpent: 0,
      overBudget: false,
      items: %{done: 0, total: 2, now: nil},
      actionable: false,
      todayHref: "/orders/o1"
    }

    props = %{order: order, timeline: timeline, dialog: nil, error: nil}
    html = SSR.render("OrderSummary", props, %{})["html"]

    assert html =~ ~s(href="/orders/o1?item=child")
    assert html =~ "builder"
    assert html =~ "Check it, tester, Blocked"
    assert html =~ "paused, out of budget"
    assert html =~ "55 min"
    assert html =~ "Now 11:05"
  end
end
