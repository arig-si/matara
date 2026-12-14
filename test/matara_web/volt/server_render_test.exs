defmodule MataraWeb.Volt.ServerRenderTest do
  use ExUnit.Case, async: false

  alias MataraWeb.Volt.SSR

  test "a form that needs the CSRF token is disabled before the page has it" do
    html = SSR.render("AppTopBar", %{links: [], email: "duck@pond.example"}, %{})["html"]
    fieldset = html |> LazyHTML.from_fragment() |> LazyHTML.query("form fieldset")

    assert LazyHTML.attribute(fieldset, "disabled") != []
    assert LazyHTML.attribute(fieldset, "data-slot") != []
  end

  test "a tooltip's content is left out until the browser can hide it" do
    moment = %{
      datetime: "2026-03-10T12:00:00Z",
      label: "Just now",
      exact: "2026-03-10 12:00:00 UTC"
    }

    floor = %{
      id: "f1",
      href: "/floors/f1",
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

  test "a Station with nothing set still shows every section, and says it is empty" do
    floor = %{
      name: "Pond",
      defaultRevision: 1,
      revisions: 1,
      stations: 1,
      open: 0,
      needsYou: 0,
      editable: false
    }

    revision = %{
      number: 1,
      frozen: false,
      isDefault: true,
      settings: %{handoffRounds: 3, runtime: [], loadOnStart: []},
      skills: [],
      secrets: [],
      extensions: [],
      more: false,
      choices: [],
      shape: nil
    }

    station = %{
      id: "s1",
      name: "planner",
      title: nil,
      job: nil,
      root: false,
      group: "pond",
      profiles: [],
      skills: []
    }

    props = %{floor: floor, revision: revision, station: station, edit: nil}
    html = SSR.render("FloorSummary", props, %{})["html"]
    dialog = html |> LazyHTML.from_fragment() |> LazyHTML.query(~s([role="dialog"]))
    text = LazyHTML.text(dialog)

    for shown <- ["Group", "Job", "No job", "Profiles", "No Profiles", "Skills", "No Skills"] do
      assert text =~ shown
    end
  end

  test "a tile switches Stations without adding history, and the open one is marked" do
    station = fn id -> %{id: id, label: id, href: "/floors/f1?station=#{id}"} end

    shape = %{id: "g0", name: "top", root: station.("s1"), sends: [], loose: []}

    revision = %{
      number: 1,
      frozen: false,
      isDefault: true,
      settings: %{handoffRounds: 3, runtime: [], loadOnStart: []},
      skills: [],
      secrets: [],
      extensions: [],
      more: false,
      choices: [],
      shape: %{shape | sends: [%{id: "s2", station: station.("s2")}]}
    }

    floor = %{
      name: "Pond",
      defaultRevision: 1,
      revisions: 1,
      stations: 2,
      open: 0,
      needsYou: 0,
      editable: false
    }

    opened = %{
      id: "s2",
      name: "s2",
      title: nil,
      job: nil,
      root: false,
      group: "pond",
      profiles: [],
      skills: []
    }

    tiles = fn open ->
      props = %{floor: floor, revision: revision, station: open, edit: nil}
      page = LazyHTML.from_fragment(SSR.render("FloorSummary", props, %{})["html"])

      for id <- ["s1", "s2"] do
        tile = LazyHTML.query(page, "a#floor-shape-station-#{id}")

        {LazyHTML.attribute(tile, "data-phx-link-state"),
         LazyHTML.attribute(tile, "aria-current")}
      end
    end

    assert tiles.(nil) == [{["push"], []}, {["push"], []}]
    assert tiles.(opened) == [{["replace"], []}, {["replace"], ["true"]}]
  end

  test "the Floor page reads a Revision's settings, Skills and references" do
    floor = %{
      name: "Pond",
      defaultRevision: 1,
      revisions: 1,
      stations: 0,
      open: 0,
      needsYou: 0,
      editable: false
    }

    revision = %{
      number: 1,
      frozen: true,
      isDefault: true,
      more: false,
      choices: [],
      shape: nil,
      settings: %{
        handoffRounds: 7,
        runtime: [%{key: "docker.image", value: "example/station:1"}],
        loadOnStart: ["playbook"]
      },
      skills: ["playbook"],
      secrets: [%{name: "crm-token", stations: ["lead", "tester"], set: false}],
      extensions: [%{identifier: "com.example.tickets", registered: true}]
    }

    empty = %{
      revision
      | settings: %{handoffRounds: 3, runtime: [], loadOnStart: []},
        skills: [],
        secrets: [],
        extensions: []
    }

    text = fn revision ->
      props = %{floor: floor, revision: revision, station: nil, edit: nil}

      SSR.render("FloorSummary", props, %{})["html"]
      |> LazyHTML.from_fragment()
      |> LazyHTML.query("#floor-revision")
      |> LazyHTML.text()
    end

    full = text.(revision)

    for shown <- [
          "A Work Order uses it",
          "docker.image",
          "example/station:1",
          "crm-token",
          "used by lead, tester",
          "Not set",
          "com.example.tickets",
          "Registered"
        ] do
      assert full =~ shown
    end

    bare = text.(empty)

    for shown <- [
          "No runtime settings.",
          "Nothing is loaded on start.",
          "This Revision has no Skills.",
          "This Revision refers to no secrets and no Extensions."
        ] do
      assert bare =~ shown
    end
  end

  test "a shared link to a Station reads it before JavaScript loads" do
    floor = %{
      name: "Pond",
      defaultRevision: 1,
      revisions: 1,
      stations: 1,
      open: 0,
      needsYou: 0,
      editable: false
    }

    revision = %{
      number: 1,
      frozen: false,
      isDefault: true,
      settings: %{handoffRounds: 3, runtime: [], loadOnStart: []},
      skills: [],
      secrets: [],
      extensions: [],
      more: false,
      choices: [],
      shape: nil
    }

    station = %{
      id: "s1",
      name: "lead",
      title: "Team Lead",
      job: "Plan the delivery.",
      root: true,
      group: "pond",
      profiles: [%{name: "default", harness: "codex", model: "gpt-6.2-sol"}],
      skills: ["playbook"]
    }

    props = %{floor: floor, revision: revision, station: station, edit: nil}
    html = SSR.render("FloorSummary", props, %{})["html"]
    dialog = html |> LazyHTML.from_fragment() |> LazyHTML.query(~s([role="dialog"]))
    text = LazyHTML.text(dialog)

    for shown <- ["Team Lead", "Plan the delivery.", "codex", "gpt-6.2-sol", "playbook"] do
      assert text =~ shown
    end
  end

  test "the Floor page reads its Revision and shape before JavaScript loads" do
    station = fn id, label -> %{id: id, label: label, href: "/floors/f1?station=#{id}"} end

    group = %{
      id: "g1",
      name: "build",
      root: station.("s3", "Builder"),
      sends: [],
      loose: []
    }

    revision = %{
      number: 2,
      frozen: true,
      isDefault: true,
      settings: %{handoffRounds: 3, runtime: [], loadOnStart: []},
      skills: [],
      secrets: [],
      extensions: [],
      more: false,
      choices:
        for number <- [2, 1] do
          %{
            id: to_string(number),
            number: number,
            frozen: number == 1,
            isDefault: number == 2,
            current: number == 2,
            href: "/floors/f1?revision=#{number}"
          }
        end,
      shape: %{
        id: "g0",
        name: "top",
        root: station.("s1", "Team Lead"),
        sends: [%{id: "s2", station: station.("s2", "research")}, %{id: "g1", group: group}],
        loose: []
      }
    }

    floor = %{
      name: "Pond",
      defaultRevision: 2,
      revisions: 2,
      stations: 3,
      open: 0,
      needsYou: 0,
      editable: false
    }

    html =
      SSR.render(
        "FloorSummary",
        %{floor: floor, revision: revision, station: nil, edit: nil},
        %{}
      )["html"]

    page = LazyHTML.from_fragment(html)
    text = fn selector -> page |> LazyHTML.query(selector) |> LazyHTML.text() end

    assert text.("#floor-revision-title") == "Revision 2"
    assert text.("#floor-revision") =~ "Switch Revision"
    assert text.("#floor-revision header") =~ "Frozen"
    assert text.("#floor-revision header") =~ "Default"
    assert LazyHTML.to_tree(LazyHTML.query(page, ~s([role="menuitem"]))) == []
    assert text.(~s(ul[aria-label="Team Lead sends to"] > li)) =~ "research"
    assert text.("#floor-shape-group-g1") =~ "Builder"
    assert text.("#floor-shape-station-s1") =~ "Team Lead"

    assert LazyHTML.attribute(LazyHTML.query(page, "a#floor-shape-station-s2"), "href") ==
             ["/floors/f1?station=s2"]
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
      floor: %{name: "Pond", href: "/floors/f1"},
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
      href: "/orders/o1"
    }

    drawer = %{
      id: "child",
      title: "Check it",
      state: "in_work",
      station: "tester",
      blocker: %{since: nil, reason: "gave up", detail: nil},
      took: "1 h",
      worked: "2 min",
      waitedToStart: "under a minute",
      waitedForReview: "under a minute",
      spent: "$0.00",
      budget: "$0.10",
      outOfBudget: false,
      requestSanitizedHtml: "<p>Check <strong>all</strong> of it.</p>",
      resultSanitizedHtml: nil,
      attachments: [%{label: "Notes", href: "/floors/f1/files/abc"}],
      returnedAttachments: [],
      happenings: [],
      transcriptHref: "/items/child/transcript"
    }

    needs_you = %{
      asks: [
        %{
          id: "ask1",
          station: "tester",
          asked: %{datetime: "2026-12-02T11:00:00Z", label: "Just now", exact: "Dec 2"},
          textSanitizedHtml: "<p>Which <em>pond</em>?</p>",
          stoppedTitle: "Check it",
          answerSanitizedHtml: nil,
          error: "Write an answer before sending it."
        }
      ],
      outOfBudget: %{spent: "$1.01", budget: "$1.00", paused: nil, stopped: ["builder"]},
      delivery: %{
        station: "builder",
        attempt: 1,
        returned: %{datetime: "2026-12-02T11:00:00Z", label: "Just now", exact: "Dec 2"},
        acceptError: nil,
        rejectError: "Say what should change before rejecting it."
      },
      pushedBack: %{
        station: "builder",
        pushed: %{datetime: "2026-12-02T11:00:00Z", label: "Just now", exact: "Dec 2"},
        round: 1,
        rounds: 5,
        textSanitizedHtml: "<p>Which hostname?</p>",
        title: "Ship it",
        request: "Build it.",
        error: nil
      }
    }

    moment = %{datetime: "2026-12-02T11:00:00Z", label: "Just now", exact: "Dec 2"}

    outcome = %{
      status: "delivered",
      attempt: 2,
      delivered: moment,
      decided: nil,
      resultSanitizedHtml: "<p>All done.</p>",
      attachments: [],
      cancelReason: nil,
      rejected: [
        %{
          attempt: 1,
          delivered: moment,
          decided: moment,
          resultSanitizedHtml: "<p>Half done.</p>",
          reason: "Add the links"
        }
      ]
    }

    request = %{
      requestSanitizedHtml: "<p>Build the thing.</p>",
      understandingSanitizedHtml: "<p>A page.</p>",
      rounds: [
        %{
          round: 1,
          rounds: 5,
          pushed: moment,
          textSanitizedHtml: "<p>Which port?</p>",
          replied: moment,
          replySanitizedHtml: "<p>Port 80.</p>"
        }
      ]
    }

    props = %{
      order: order,
      timeline: timeline,
      needsYou: needs_you,
      outcome: outcome,
      request: request,
      item: drawer,
      dialog: nil,
      error: nil
    }

    html = SSR.render("OrderSummary", props, %{})["html"]

    assert html =~ ~s(href="/orders/o1?item=child")
    assert html =~ "<strong>all</strong>"
    assert html =~ "The agent gave up."
    assert html =~ "tester asks"
    assert html =~ "Which hostname?"
    assert html =~ "Send back to the Floor"
    assert html =~ "Delivered. Review the result."
    assert html =~ ~s(href="#outcome")
    assert html =~ "All done."
    assert html =~ "Why you rejected it"
    assert html =~ "Build the thing."
    assert html =~ "Earlier round with the Floor"
    assert html =~ "Say what should change before rejecting it."
    assert html =~ "<em>pond</em>"
    assert html =~ "Stopped until you answer: Check it"
    assert html =~ "Write an answer before sending it."
    assert html =~ "Stopped unfinished: builder"
    assert html =~ "lucide-paperclip"
    refute html =~ "drawer-backdrop"
    assert html =~ ~s(data-phx-link-state="replace")
    assert html =~ "builder"
    assert html =~ "Check it, tester, Blocked"
    assert html =~ "paused, out of budget"
    assert html =~ "55 min"
    assert html =~ "Now 11:05"
  end

  test "the account settings forms read before JavaScript loads" do
    form = fn values -> %{name: "user", values: values, errors: %{}} end

    props = %{
      currentEmail: "duck@pond.example",
      emailEnabled: true,
      email: form.(%{email: "duck@pond.example"}),
      password: form.(%{password: "", password_confirmation: ""}),
      passwordRules: %{min: 12, max: 72, tooShort: "short", tooLong: "long", mismatch: "no"},
      submitPassword: false,
      updatePasswordAction: "/users/update-password"
    }

    page = LazyHTML.from_fragment(SSR.render("AccountSettings", props, %{})["html"])
    attribute = &LazyHTML.attribute(LazyHTML.query(page, &1), &2)

    assert attribute.("#password_form", "action") == ["/users/update-password"]
    assert attribute.("#password_form fieldset", "disabled") != []

    assert attribute.(~s(input[name="user[email]"][type="email"]), "value") == [
             "duck@pond.example"
           ]

    assert attribute.(~s(input[type="password"]), "name") ==
             ["user[password]", "user[password_confirmation]"]

    assert attribute.("#email_form button[type=submit]", "data-disabled") == []

    off = SSR.render("AccountSettings", %{props | emailEnabled: false}, %{})["html"]
    button = off |> LazyHTML.from_fragment() |> LazyHTML.query("#email_form button[type=submit]")

    assert LazyHTML.attribute(button, "data-disabled") != []
    assert off =~ "Email sending is off on this installation."
  end

  test "the log in page offers a link by email only when email is on" do
    props = %{
      email: "",
      signedIn: false,
      logInAction: "/users/log-in",
      emailLogIn: true,
      mailboxHref: nil
    }

    on = SSR.render("LogIn", props, %{})["html"]
    off = SSR.render("LogIn", %{props | emailLogIn: false}, %{})["html"]

    assert on =~ "Log in with email"
    refute off =~ "Log in with email"
    assert off =~ "login_form_password"
  end

  test "a delivery with nothing written says so, for the result and for the request" do
    html = render_order(%{status: "delivered", attempt: 1}, %{})

    assert html =~ "No result was written."
    assert html =~ "No request was written."
    refute html =~ "Nothing has been delivered yet."
  end

  test "an outcome with nothing delivered says so" do
    assert render_order(%{}, %{}) =~ "Nothing has been delivered yet."
  end

  defp render_order(outcome, request) do
    moment = %{datetime: "2026-12-02T10:00:00Z", label: "Just now", exact: "Dec 2"}

    order = %{
      title: "Ship it",
      floor: %{name: "Pond", href: "/floors/f1"},
      submission: "Revision 1",
      submitted: moment,
      step: %{current: "Delivered", next: "Accepted", number: 4, total: 5},
      state: %{label: "Delivered for", duration: "1 h", ended: nil, note: nil},
      spent: "$0.00",
      budget: "$1.00",
      percentSpent: 0,
      overBudget: false,
      items: %{done: 0, total: 1, now: nil},
      actionable: false,
      href: "/orders/o1"
    }

    empty_outcome = %{
      status: "none",
      attempt: nil,
      delivered: nil,
      decided: nil,
      resultSanitizedHtml: nil,
      attachments: [],
      cancelReason: nil,
      rejected: []
    }

    empty_request = %{requestSanitizedHtml: nil, understandingSanitizedHtml: nil, rounds: []}

    props = %{
      order: order,
      timeline: nil,
      needsYou: nil,
      item: nil,
      dialog: nil,
      error: nil,
      outcome: Map.merge(empty_outcome, outcome),
      request: Map.merge(empty_request, request)
    }

    SSR.render("OrderSummary", props, %{})["html"]
  end
end
