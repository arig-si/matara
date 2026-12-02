defmodule MataraWeb.Mcp.CustomerSnapshotTest do
  use Matara.DataCase, async: true

  alias Matara.{AcceptanceFixtures, Accounts, Floors, Work}
  alias Matara.History.Event
  alias Matara.Work.{ApprovalRequest, Approvals, Item}
  alias MataraWeb.Mcp.CustomerTools

  @cutoff ~U[2030-01-01 00:00:00.000000Z]
  @early DateTime.add(@cutoff, -1, :second)
  @late DateTime.add(@cutoff, 1, :second)
  @empty_page %{"data" => [], "next_after" => nil}

  setup do
    owner = person(:owner)
    submitter = person(:member)
    {:ok, floor} = Floors.create_floor(owner, %{"name" => "Customer snapshot"})
    revision = floor.default_revision_id
    {:ok, %{data: [group]}} = Floors.list_groups(owner, revision, %{})
    station(owner, revision, group.id, "lead")
    sibling = station(owner, revision, group.id, "documentation")

    {:ok, build_group} =
      Floors.create_group(owner, revision, %{"name" => "delivery", "parent_group_id" => group.id})

    build = station(owner, revision, build_group.id, "build")
    verify = station(owner, revision, build_group.id, "verify")
    runtime_token = AcceptanceFixtures.runtime_fixture(owner.user)
    {:ok, runtime} = Accounts.authenticate_token(runtime_token)

    %{
      owner: owner,
      submitter: submitter,
      floor: floor.id,
      build: build.id,
      verify: verify.id,
      sibling: sibling.id,
      runtime: runtime
    }
  end

  test "wait admission validates the order ID and filters and baselines the latest genuine root entry",
       ctx do
    %{order: order, root: root, runner: runner} = submit(ctx)
    assert %Event{seq: submitted_seq} = event(root, "submitted")

    assert %{
             work_order_id: ^order,
             timeout_seconds: 300,
             on: categories,
             after_seq: ^submitted_seq
           } = spec = admit(ctx.submitter, order)

    assert map_size(spec) == 4
    assert Enum.map(categories, &to_string/1) == ~w(needs_you trouble state_change)
    assert :pending = evaluate(ctx.submitter, spec)

    act(runner, root, "commit", %{"understanding" => "Ready"})
    assert %Event{seq: committed_seq} = event(root, "committed")
    question(runner, root, "A later non-entry event")
    assert event(root, "question_asked").seq > committed_seq

    assert %{timeout_seconds: 3600, on: filtered, after_seq: ^committed_seq} =
             admit(ctx.submitter, order, %{
               "on" => ["state_change", "trouble"],
               "timeout_seconds" => 3600
             })

    assert Enum.map(filtered, &to_string/1) == ~w(trouble state_change)
    assert %{timeout_seconds: 1} = admit(ctx.submitter, order, %{"timeout_seconds" => 1})

    for args <- [
          %{"timeout_seconds" => 0},
          %{"timeout_seconds" => 3601},
          %{"timeout_seconds" => 1.5},
          %{"timeout_seconds" => nil},
          %{"on" => []},
          %{"on" => ["trouble", "trouble"]},
          %{"on" => ["unknown"]},
          %{"on" => nil}
        ] do
      assert {:error, _} = call(ctx.submitter, "wait_on_work_order", order, args)
    end

    for tool <- ~w(get_work_order wait_on_work_order) do
      assert {:error, :not_found} = call(ctx.submitter, tool, root)
      assert {:error, :not_found} = call(ctx.submitter, tool, Ecto.UUID.generate())
      assert {:error, _} = call(runner, tool, order)
    end
  end

  test "delegated Questions follow the submitter and nested approvals follow the customer and Owner",
       ctx do
    customer = person(:viewer)
    member = person(:member)
    admin = person(:admin)
    %{order: order, root: root, runner: runner} = submit(ctx, customer)
    child = child(runner, root, ctx.build)
    child_runner = runner(ctx.runtime, child)
    grandchild = child(child_runner, child, ctx.verify)
    grant = raise_approval(ctx, grandchild)
    submitter_id = ctx.submitter.subject_id
    root_station = runner.station_id

    station_question = question(child_runner, child, "Internal question")
    question_id = question(runner, root, "Which release?\nInclude the date.")
    approval_id = grant.id

    assert %{
             "approval_waiting" => true,
             "needs_you" => %{
               "questions" => %{
                 "data" => [
                   %{
                     "kind" => "question",
                     "question_id" => ^question_id,
                     "id" => ^question_id,
                     "item_id" => ^root,
                     "asking_station_id" => ^root_station,
                     "regarding_id" => nil,
                     "text" => "Which release?\nInclude the date.",
                     "asked_to" => %{"kind" => "user", "id" => ^submitter_id},
                     "wait" => false,
                     "state" => "open",
                     "answer" => nil,
                     "answered_by" => nil,
                     "answered_at" => nil
                   }
                 ],
                 "next_after" => nil
               },
               "approval_requests" => @empty_page
             }
           } = snapshot(ctx.submitter, order, %{"limit" => 1})

    assert %{
             "needs_you" => %{
               "questions" => @empty_page,
               "approval_requests" => %{"data" => [approval], "next_after" => nil}
             }
           } = snapshot(customer, order)

    assert approval == %{
             "kind" => "approval_request",
             "id" => approval_id,
             "approval_request_id" => approval_id,
             "work_order_id" => order,
             "work_item_id" => grandchild,
             "station_id" => ctx.verify,
             "station_name" => "verify",
             "attempt" => 1,
             "run" => 0,
             "state" => "waiting",
             "raised_at" => DateTime.to_iso8601(grant.raised_at),
             "tool_name" => "record",
             "title" => "Record delivery",
             "reason" => nil,
             "offered_actions" => ["allow_once", "reject"]
           }

    for reader <- [member, admin] do
      assert %{
               "work_order_id" => ^order,
               "approval_waiting" => true,
               "needs_you" => %{"questions" => @empty_page, "approval_requests" => @empty_page}
             } = snapshot(reader, order)

      assert :pending = evaluate(reader, admit(reader, order))
    end

    assert %{
             "needs_you" => %{
               "questions" => %{"data" => [%{"id" => ^question_id}]},
               "approval_requests" => %{"data" => [^approval]}
             }
           } = snapshot(ctx.owner, order, %{"limit" => 1})

    assert match_signal(ctx.owner, order, "needs_you") == %{
             "kind" => "question",
             "question_id" => question_id,
             "work_item_id" => root,
             "text" => "Which release?\nInclude the date."
           }

    assert match_signal(customer, order, "needs_you") == %{
             "kind" => "approval_request",
             "approval_request_id" => approval_id,
             "work_item_id" => grandchild
           }

    assert {:error, :forbidden} = Work.answer_question(member, question_id, %{"answer" => "May?"})

    assert {:error, :forbidden} =
             Work.answer_question(ctx.owner, station_question, %{"answer" => "Internal"})

    assert {:ok, %{state: "answered"}} =
             Work.answer_question(ctx.owner, question_id, %{"answer" => "June 1."})

    assert %{"needs_you" => %{"questions" => @empty_page}} = snapshot(ctx.submitter, order)
    assert :pending = evaluate(ctx.submitter, admit(ctx.submitter, order))
  end

  test "collection cursors are exclusive and independent and return fresh root state", ctx do
    %{order: order, root: root, runner: runner} = submit(ctx)
    %{root: other_root, runner: other_runner} = submit(ctx)
    question(other_runner, other_root, "Question on another order")
    raise_approval(ctx, other_root)

    child = child(runner, root, ctx.build)
    child_runner = runner(ctx.runtime, child)
    question(child_runner, child, "A Station-addressed question")

    first_question = question(runner, root, "First")
    second_question = question(runner, root, "Second", true)
    [first_approval, second_approval] = approval_ids(ctx, child)
    sibling = child(runner, root, ctx.sibling)
    [first_trouble, second_trouble] = Enum.sort([child, sibling])
    for item <- [child, sibling], do: report_waiting(ctx, item)

    assert %{
             "state" => "in_handoff",
             "needs_you" => %{
               "questions" => %{
                 "data" => [%{"question_id" => ^first_question}],
                 "next_after" => ^first_question
               },
               "approval_requests" => %{
                 "data" => [%{"approval_request_id" => ^first_approval}],
                 "next_after" => ^first_approval
               }
             },
             "trouble" => %{
               "data" => [%{"work_item_id" => ^first_trouble}],
               "next_after" => ^first_trouble
             }
           } = snapshot(ctx.submitter, order, %{"limit" => 1})

    assert %{"question_id" => ^first_question} = match_signal(ctx.submitter, order, "needs_you")

    assert {:ok, _} =
             Work.answer_question(ctx.submitter, first_question, %{"answer" => "First answered"})

    act(ctx.submitter, root, "change_budget", %{"delta_nano" => 5})

    assert %{
             "state" => "in_handoff",
             "budget_nano" => 10_005,
             "needs_you" => %{
               "questions" => %{
                 "data" => [%{"question_id" => ^second_question, "wait" => true}],
                 "next_after" => nil
               },
               "approval_requests" => %{
                 "data" => [%{"approval_request_id" => ^first_approval}],
                 "next_after" => ^first_approval
               }
             },
             "trouble" => %{"data" => [%{"work_item_id" => ^second_trouble}], "next_after" => nil}
           } =
             snapshot(ctx.submitter, order, %{
               "limit" => 1,
               "questions_after" => first_question,
               "trouble_after" => first_trouble
             })

    assert %{
             "needs_you" => %{
               "questions" => @empty_page,
               "approval_requests" => %{
                 "data" => [%{"approval_request_id" => ^second_approval}],
                 "next_after" => nil
               }
             },
             "trouble" => @empty_page
           } =
             snapshot(ctx.submitter, order, %{
               "limit" => 1,
               "questions_after" => second_question,
               "approvals_after" => first_approval,
               "trouble_after" => second_trouble
             })

    assert %{"needs_you" => %{"approval_requests" => @empty_page}} =
             snapshot(ctx.submitter, order, %{"approvals_after" => second_approval})

    for args <- [
          %{"limit" => 0},
          %{"limit" => 101},
          %{"approvals_after" => "invalid"},
          %{"questions_after" => "invalid"},
          %{"trouble_after" => "invalid"}
        ] do
      assert {:error, _} = call(ctx.submitter, "get_work_order", order, args)
    end

    assert %{"question_id" => ^second_question} = match_signal(ctx.submitter, order, "needs_you")

    assert %{"work_item_id" => ^first_trouble} =
             match_signal(ctx.submitter, order, "trouble", ["trouble"])
  end

  test "trouble finds a grandchild beyond 100 healthy items and paginates all findings per item",
       ctx do
    %{order: order, root: root, runner: runner} = submit(ctx)
    child = child(runner, root, ctx.build)
    grandchild = child(runner(ctx.runtime, child), child, ctx.verify)
    verify = ctx.verify

    healthy =
      for n <- 1..101 do
        %{
          id: ordered_id(n),
          order_id: order,
          parent_id: root,
          station_id: ctx.build,
          customer_station_id: runner.station_id,
          title: "Healthy",
          state: "in_handoff",
          attempt: 1,
          budget_nano: 1,
          own_spend_nano: 0,
          spent_nano: 0,
          wanted: %{"value" => "running", "run" => 0}
        }
      end

    assert {101, nil} = Repo.insert_all(Item, healthy)

    actual = report_waiting(ctx, grandchild)

    waiting = %{
      "kind" => "waiting",
      "waiting_for" => "dependency",
      "reason" => "Waiting for input",
      "run" => 0,
      "since" => actual["since"]
    }

    assert %{
             "trouble" => %{
               "data" => [
                 %{
                   "work_item_id" => ^grandchild,
                   "station_id" => ^verify,
                   "title" => "Dependency",
                   "state" => "in_handoff",
                   "findings" => [^waiting]
                 }
               ],
               "next_after" => nil
             }
           } = snapshot(ctx.submitter, order, %{"limit" => 1})

    assert match_signal(ctx.submitter, order, "trouble", ["trouble"]) ==
             Map.merge(waiting, %{"work_item_id" => grandchild, "station_id" => verify})

    since = DateTime.to_iso8601(@early)
    silence = %{"since" => since, "run" => 0, "heard_at" => nil}

    update_item(grandchild,
      held_kind: "not_responding",
      held_detail: nil,
      wanted: %{
        "value" => "idle",
        "reason" => "held_not_responding",
        "detail" => "No response",
        "since" => since,
        "run" => 0
      },
      not_responding: silence
    )

    hold = %{
      "kind" => "hold",
      "held_kind" => "not_responding",
      "held_detail" => "No response",
      "since" => since
    }

    silence = Map.put(silence, "kind", "not_responding")

    assert %{
             "trouble" => %{
               "data" => [
                 %{"work_item_id" => ^grandchild, "findings" => [^hold, ^waiting, ^silence]}
               ]
             }
           } = snapshot(ctx.submitter, order)

    assert match_signal(ctx.submitter, order, "trouble", ["trouble"]) ==
             Map.merge(hold, %{"work_item_id" => grandchild, "station_id" => verify})

    assert %{"trouble" => @empty_page} =
             snapshot(ctx.submitter, order, %{"limit" => 1, "trouble_after" => grandchild})

    # Terminal items can retain old projections. A Session alone is not Runtime Actual.
    update_item(grandchild, state: "accepted")
    update_item(child, session: %{"status" => "waiting", "waiting_for" => "approval"})

    assert %{"trouble" => @empty_page, "approval_waiting" => false} =
             snapshot(ctx.submitter, order)

    assert :pending = evaluate(ctx.submitter, admit(ctx.submitter, order))
  end

  test "crash and Hold are separate findings and a retried image report stays cleared", ctx do
    %{order: order, root: root, runner: runner} = submit(ctx)
    crash = child(runner, root, ctx.build)
    image = child(runner, root, ctx.sibling)

    assert {:ok, %{held_kind: "crashes", actual: actual}} =
             Work.report_actual(ctx.runtime, crash, %{
               "value" => "crashed",
               "crashes" => 3,
               "reason" => "Exited",
               "run" => 1
             })

    assert {:ok, %{held_kind: "image_incompatible"}} =
             Work.report_actual(ctx.runtime, image, %{
               "value" => "image_incompatible",
               "reason" => "Missing support",
               "run" => 1
             })

    since = actual["since"]

    assert %{
             "trouble" => %{
               "data" => [
                 %{
                   "work_item_id" => ^crash,
                   "findings" => [
                     %{"kind" => "hold", "held_kind" => "crashes"},
                     %{
                       "kind" => "crashed",
                       "crashes" => 3,
                       "reason" => "Exited",
                       "since" => ^since,
                       "run" => 1
                     }
                   ]
                 },
                 %{
                   "work_item_id" => ^image,
                   "findings" => [
                     %{
                       "kind" => "hold",
                       "held_kind" => "image_incompatible",
                       "held_detail" => "Missing support"
                     }
                   ]
                 }
               ]
             }
           } = snapshot(ctx.submitter, order)

    assert %{actual: %{"value" => "image_incompatible"}, held_kind: nil} =
             act(ctx.owner, image, "retry", %{})

    assert %{"trouble" => %{"data" => [%{"work_item_id" => ^crash}], "next_after" => nil}} =
             snapshot(ctx.submitter, order)

    act(ctx.submitter, root, "cancel", %{"reason" => "Cancel the order"})
    assert %{"trouble" => @empty_page} = snapshot(ctx.submitter, order)
    spec = admit(ctx.submitter, order, %{"on" => ["trouble"]})
    assert :pending = evaluate(ctx.submitter, spec)
    assert_timeout(ctx.submitter, spec, root, "cancelled")
  end

  test "Viewers read the full current review but only members get the review action", ctx do
    viewer = person(:viewer)
    member = person(:member)
    %{order: order, root: root, runner: runner} = submit(ctx)
    commitment = "Commitment\n" <> String.duplicate("β", 1_100) <> "\nEnd of commitment"
    result = "Review\n" <> String.duplicate("é", 5_100) <> "\nEnd of result"

    act(runner, root, "commit", %{"understanding" => commitment})
    act(runner, root, "return", %{"result" => result})
    question_id = question(runner, root, "An open Question during review")

    assert %{
             "work_order_id" => ^order,
             "root_item_id" => ^root,
             "state" => "in_review",
             "root" => %{
               "id" => ^root,
               "commitment" => ^commitment,
               "result" => ^result,
               "attempt" => 1,
               "returned_attempt" => 1
             },
             "needs_you" => %{"root" => []}
           } = snapshot(viewer, order)

    assert %{"needs_you" => %{"root" => [%{"kind" => "review", "work_item_id" => ^root}]}} =
             snapshot(member, order)

    assert %{"kind" => "review", "work_item_id" => ^root} =
             match_signal(member, order, "needs_you")

    assert %{"kind" => "question", "question_id" => ^question_id} =
             match_signal(ctx.submitter, order, "needs_you", ["state_change", "needs_you"])

    assert %{"kind" => "root_state", "state" => "in_review", "work_item_id" => ^root} =
             match_signal(viewer, order, "state_change")

    spec = admit(ctx.submitter, order, %{"on" => ["trouble"]})
    assert :pending = evaluate(ctx.submitter, spec)
    assert_timeout(ctx.submitter, spec, root, "in_review")
    assert {:error, :forbidden} = Work.act(viewer, root, "accept", %{})

    act(member, root, "reject", %{"reason" => "One more pass"})

    assert %{
             "state" => "in_work",
             "root" => %{"attempt" => 2, "returned_attempt" => 1, "result" => ^result},
             "needs_you" => %{"root" => []}
           } = snapshot(member, order)
  end

  test "push-back detail and budget or Hold needs come only from the root and require a member",
       ctx do
    viewer = person(:viewer)
    %{order: order, root: root, runner: runner} = submit(ctx)
    child = child(runner, root, ctx.build)
    child_runner = runner(ctx.runtime, child)
    act(runner, root, "push_back", %{"reasons" => "Clarify the\nroot request"})
    act(child_runner, child, "push_back", %{"reasons" => "A later child push-back"})

    assert %Event{seq: pushed_back_seq, detail: %{"rounds" => rounds}} =
             event(root, "pushed_back")

    assert %{
             "needs_you" => %{
               "root" => [
                 %{
                   "kind" => "push_back",
                   "work_item_id" => ^root,
                   "reasons" => "Clarify the\nroot request",
                   "round" => 1,
                   "rounds" => ^rounds
                 }
               ]
             }
           } = snapshot(ctx.submitter, order)

    assert %{"kind" => "push_back", "work_item_id" => ^root} =
             match_signal(ctx.submitter, order, "needs_you")

    assert {1, _} = Repo.delete_all(from(e in Event, where: e.seq == ^pushed_back_seq))

    assert %{
             "needs_you" => %{
               "root" => [
                 %{"kind" => "push_back", "reasons" => nil, "round" => 1, "rounds" => nil}
               ]
             }
           } = snapshot(ctx.submitter, order)

    act(ctx.submitter, root, "amend", %{"reply" => "Clarified"})
    assert %{"needs_you" => %{"root" => []}} = snapshot(ctx.submitter, order)
    assert :pending = evaluate(ctx.submitter, admit(ctx.submitter, order))

    act(runner, root, "commit", %{"understanding" => "Ready"})

    assert {:ok, %{held_kind: "gave_up"}} =
             Work.report_session(runner, root, %{
               "status" => "gave_up",
               "reason" => "Stuck",
               "run" => 0
             })

    assert %{"kind" => "hold", "held_kind" => "gave_up", "work_item_id" => ^root} =
             match_signal(ctx.submitter, order, "needs_you")

    assert {:ok, %{state: "paused", spent_nano: 10_000}} =
             Work.report_spend(runner, root, %{"amount_nano" => 10_000, "model" => "qa"})

    assert %{
             "state" => "paused",
             "budget_nano" => 10_000,
             "spent_nano" => 10_000,
             "needs_you" => %{
               "root" => [
                 %{"kind" => "budget", "work_item_id" => ^root},
                 %{
                   "kind" => "hold",
                   "work_item_id" => ^root,
                   "held_kind" => "gave_up",
                   "held_detail" => "Stuck"
                 }
               ]
             },
             "trouble" => %{
               "data" => [
                 %{
                   "work_item_id" => ^root,
                   "findings" => [
                     %{
                       "kind" => "hold",
                       "held_kind" => "gave_up",
                       "held_detail" => "Stuck",
                       "since" => nil
                     }
                   ]
                 }
               ]
             }
           } = snapshot(ctx.submitter, order)

    assert %{"kind" => "budget", "work_item_id" => ^root} =
             match_signal(ctx.submitter, order, "needs_you", ["trouble", "needs_you"])

    assert %{"needs_you" => %{"root" => []}} = snapshot(viewer, order)

    assert %{"kind" => "hold"} =
             match_signal(viewer, order, "trouble", ["state_change", "trouble"])
  end

  test "state_change retains the first timely root exit through reentry and ignores child exits",
       ctx do
    %{order: order, root: root, runner: runner} = submit(ctx)
    member = person(:member)
    spec = admit(member, order, %{"on" => ["state_change"]})
    assert :pending = evaluate(member, spec)

    act(runner, root, "commit", %{"understanding" => "Ready"})
    child = child(runner, root, ctx.build)
    child_runner = runner(ctx.runtime, child)
    act(child_runner, child, "commit", %{"understanding" => "Ready"})
    act(child_runner, child, "return", %{"result" => "Child delivery"})
    assert :pending = evaluate(member, spec)
    assert %{"needs_you" => %{"root" => []}} = snapshot(member, order)

    act(member, root, "amend", %{"reply" => "Update the scope"})
    assert %Event{seq: first_exit} = event(root, "amended")
    set_event_at(first_exit, @cutoff)
    handoff = admit(member, order, %{"on" => ["state_change"]})
    assert %{after_seq: ^first_exit} = handoff
    assert :pending = evaluate(member, handoff)

    act(runner, root, "commit", %{"understanding" => "Ready again"})
    act(member, root, "amend", %{"reply" => "Update once more"})
    set_event_at(event(root, "amended").seq, @cutoff)
    act(runner, root, "commit", %{"understanding" => "Ready a third time"})

    assert evaluate(member, spec, true) == %{
             "work_order_id" => order,
             "root_item_id" => root,
             "reason" => "state_change",
             "state" => "in_work",
             "signal" => %{
               "kind" => "left_in_work",
               "work_item_id" => root,
               "from_state" => "in_work",
               "to_state" => "in_handoff",
               "seq" => first_exit
             }
           }

    fresh = admit(member, order, %{"on" => ["state_change"]})
    assert :pending = evaluate(member, fresh)

    act(member, root, "amend", %{"reply" => "An amendment after the cutoff"})
    set_event_at(event(root, "amended").seq, @late)
    act(runner, root, "commit", %{"understanding" => "Ready after the cutoff"})
    assert_timeout(member, fresh, root, "in_work")
  end

  test "deadline filters Questions and approvals before selecting the smallest qualifying ID",
       ctx do
    %{order: order, root: root, runner: runner} = submit(ctx)
    spec = admit(ctx.submitter, order, %{"on" => ["needs_you"]})

    [late_question, timely_question] =
      Enum.sort([question(runner, root, "One"), question(runner, root, "Two")])

    set_question_at(late_question, @late)
    set_question_at(timely_question, @cutoff)

    [late_approval, timely_approval] = approval_ids(ctx, root)

    assert {1, _} =
             Repo.update_all(from(a in ApprovalRequest, where: a.id == ^late_approval),
               set: [raised_at: @late]
             )

    assert {1, _} =
             Repo.update_all(from(a in ApprovalRequest, where: a.id == ^timely_approval),
               set: [raised_at: @cutoff]
             )

    assert %{"reason" => "needs_you", "signal" => %{"question_id" => ^late_question}} =
             evaluate(ctx.submitter, spec)

    assert %{"reason" => "needs_you", "signal" => %{"question_id" => ^timely_question}} =
             evaluate(ctx.submitter, spec, true)

    assert {:ok, _} = Work.answer_question(ctx.submitter, timely_question, %{"answer" => "Yes"})

    assert %{"reason" => "needs_you", "signal" => %{"approval_request_id" => ^timely_approval}} =
             evaluate(ctx.submitter, spec, true)

    assert {:ok, _} =
             Work.answer_approval_request(ctx.submitter, timely_approval, %{"action" => "reject"})

    assert_timeout(ctx.submitter, spec, root, "in_handoff")
  end

  test "deadline evidence belongs to each current finding, including a masked Hold", ctx do
    %{order: order, root: root, runner: runner} = submit(ctx)
    spec = admit(ctx.submitter, order, %{"on" => ["trouble"]})
    early = DateTime.to_iso8601(@early)
    # These spellings compare in the opposite order when treated as strings.
    late = "2029-12-31T23:00:01.000000-01:00"

    early_actual = %{
      "value" => "waiting",
      "reason" => nil,
      "waiting_for" => "input",
      "run" => 0,
      "since" => early
    }

    update_item(root,
      held_kind: "gave_up",
      held_detail: "Stuck",
      wanted: %{"value" => "idle", "reason" => "held_gave_up", "since" => late, "run" => 0},
      actual: early_actual
    )

    assert %{"reason" => "trouble", "signal" => %{"kind" => "hold"}} =
             evaluate(ctx.submitter, spec)

    assert %{"reason" => "trouble", "signal" => %{"kind" => "waiting", "work_item_id" => ^root}} =
             evaluate(ctx.submitter, spec, true)

    timely_child = child(runner, root, ctx.build)
    update_item(timely_child, actual: early_actual)
    update_item(root, actual: Map.put(early_actual, "since", late))

    assert %{
             "reason" => "trouble",
             "signal" => %{"kind" => "waiting", "work_item_id" => ^timely_child}
           } = evaluate(ctx.submitter, spec, true)

    update_item(timely_child, actual: nil)

    update_item(root,
      held_kind: nil,
      held_detail: nil,
      actual: %{"value" => "running", "run" => 0}
    )

    assert_timeout(ctx.submitter, spec, root, "in_handoff")

    act(runner, root, "commit", %{"understanding" => "Ready"})

    assert {:ok, _} =
             Work.report_session(runner, root, %{
               "status" => "gave_up",
               "reason" => "Stuck",
               "run" => 0
             })

    assert {:ok, %{state: "paused"}} =
             Work.report_spend(runner, root, %{"amount_nano" => 10_000, "model" => "qa"})

    from(e in Event, where: e.item_id == ^root) |> Repo.update_all(set: [at: @early])

    assert %{"reason" => "trouble", "signal" => %{"kind" => "hold", "held_kind" => "gave_up"}} =
             evaluate(ctx.submitter, spec, true)

    assert {:ok, _} = Work.report_spend(runner, root, %{"amount_nano" => 1, "model" => "qa"})
    set_event_at(event(root, "spend_reported").seq, @late)
    assert_timeout(ctx.submitter, spec, root, "paused")
  end

  test "a later Question answer does not supersede a masked Hold's Item evidence", ctx do
    %{order: order, root: root, runner: runner} = submit(ctx)
    spec = admit(ctx.submitter, order, %{"on" => ["trouble"]})
    question_id = question(runner, root, "Please confirm")
    act(runner, root, "commit", %{"understanding" => "Ready"})

    assert {:ok, %{held_kind: "gave_up"}} =
             Work.report_session(runner, root, %{
               "status" => "gave_up",
               "reason" => "Stuck",
               "run" => 0
             })

    assert {:ok, %{state: "paused"}} =
             Work.report_spend(runner, root, %{"amount_nano" => 10_000, "model" => "qa"})

    assert Repo.get!(Item, root).wanted["reason"] == "budget"
    from(e in Event, where: e.item_id == ^root) |> Repo.update_all(set: [at: @early])

    assert {:ok, _} = Work.answer_question(ctx.submitter, question_id, %{"answer" => "Confirmed"})
    set_event_at(event(root, "question_answered").seq, @late)

    assert %{"reason" => "trouble", "signal" => %{"kind" => "hold", "work_item_id" => ^root}} =
             evaluate(ctx.submitter, spec, true)
  end

  test "cutoff accepts historical timestamp spelling at equality and skips invalid evidence",
       ctx do
    %{order: order, root: root, runner: runner} = submit(ctx)
    spec = admit(ctx.submitter, order, %{"on" => ["trouble"]})
    valid_item = child(runner, root, ctx.build)

    actual = %{"value" => "waiting", "waiting_for" => "input", "run" => 0}
    timestamp = "2030-01-01 01:00:00+01:00"
    update_item(root, actual: Map.put(actual, "since", "2029-02-30T00:00:00Z"))
    update_item(valid_item, actual: Map.put(actual, "since", timestamp))

    assert %{
             "reason" => "trouble",
             "signal" => %{
               "kind" => "waiting",
               "work_item_id" => ^valid_item,
               "since" => ^timestamp
             }
           } = evaluate(ctx.submitter, spec, true)

    update_item(valid_item, actual: Map.put(actual, "since", "2029-12-31 23:00:00+01:00"))

    assert %{"reason" => "trouble", "signal" => %{"work_item_id" => ^valid_item}} =
             evaluate(ctx.submitter, spec, true)

    update_item(valid_item, actual: Map.put(actual, "since", "yesterday"))
    assert_timeout(ctx.submitter, spec, root, "in_handoff")
  end

  test "a root level uses its latest genuine state entry as deadline evidence", ctx do
    %{order: order, root: root, runner: runner} = submit(ctx)
    act(runner, root, "commit", %{"understanding" => "Ready"})
    act(runner, root, "return", %{"result" => "First delivery"})
    set_event_at(event(root, "returned").seq, @early)
    act(ctx.submitter, root, "reject", %{"reason" => "One more pass"})
    act(runner, root, "return", %{"result" => "Second delivery"})
    seq = event(root, "returned").seq
    spec = admit(ctx.submitter, order)
    set_event_at(seq, @late)

    assert %{"reason" => "needs_you", "signal" => %{"kind" => "review"}} =
             evaluate(ctx.submitter, spec)

    assert_timeout(ctx.submitter, spec, root, "in_review")
    set_event_at(seq, @cutoff)

    assert %{"reason" => "needs_you", "signal" => %{"kind" => "review"}} =
             evaluate(ctx.submitter, spec, true)
  end

  test "retained approval results are reauthorized against the current recipient and stored order",
       ctx do
    customer = person(:member)
    %{order: order, root: root} = submit(ctx, customer)
    %{order: other_order} = submit(ctx)
    grant = raise_approval(ctx, root)
    approval_id = grant.id

    assert {:ok, payload} = evaluate_result(customer, admit(customer, order), false)

    assert %{"reason" => "needs_you", "signal" => %{"approval_request_id" => ^approval_id}} =
             json(payload)

    assert :ok = authorize_result(customer, order, payload)
    assert :ok = authorize_result(ctx.submitter, order, nil)
    assert {:error, _} = authorize_result(ctx.submitter, order, payload)

    mismatched =
      payload
      |> Map.replace(:work_order_id, other_order)
      |> Map.replace("work_order_id", other_order)

    assert {:error, _} = authorize_result(ctx.owner, other_order, mismatched)

    assert {:ok, %{state: "answered"}} =
             Work.answer_approval_request(customer, approval_id, %{"action" => "reject"})

    assert :ok = authorize_result(customer, order, payload)
    assert :ok = authorize_result(ctx.owner, order, payload)
    assert %{"needs_you" => %{"approval_requests" => @empty_page}} = snapshot(customer, order)

    Matara.Work.Order
    |> Repo.get!(order)
    |> change(customer_id: ctx.submitter.subject_id)
    |> Repo.update!()

    assert {:error, _} = authorize_result(customer, order, payload)
    assert :ok = authorize_result(ctx.submitter, order, payload)
  end

  test "wait evaluation and retained result access recheck a revoked Person credential", ctx do
    %{order: order, runner: runner} = submit(ctx)
    spec = admit(ctx.submitter, order)
    assert :pending = evaluate(ctx.submitter, spec)
    assert :ok = authorize_result(ctx.submitter, order, nil)
    assert {:error, _} = authorize_result(runner, order, nil)
    assert {:error, :not_found} = authorize_result(ctx.submitter, Ecto.UUID.generate(), nil)

    assert {:ok, _} = Accounts.revoke_token(ctx.owner, ctx.submitter.token_id)
    assert {:error, :unauthenticated} = call(ctx.submitter, "get_work_order", order)
    assert {:error, :unauthenticated} = call(ctx.submitter, "wait_on_work_order", order)
    assert {:error, :unauthenticated} = evaluate(ctx.submitter, spec, true)
    assert {:error, :unauthenticated} = authorize_result(ctx.submitter, order, nil)
  end

  defp call(scope, tool, order, args \\ %{}) do
    invoke(:call, [scope, tool, Map.put(args, "work_order_id", order)])
  end

  defp snapshot(scope, order, args \\ %{}) do
    assert {:ok, payload} = call(scope, "get_work_order", order, args)
    json(payload)
  end

  defp admit(scope, order, args \\ %{}) do
    assert {:wait, spec} = call(scope, "wait_on_work_order", order, args)
    spec
  end

  defp evaluate(scope, spec, deadline_reached? \\ false) do
    case evaluate_result(scope, spec, deadline_reached?) do
      {:ok, payload} -> json(payload)
      {:error, _} = error -> error
      :pending -> :pending
    end
  end

  defp evaluate_result(scope, spec, deadline_reached?) do
    invoke(:evaluate, [scope, Map.put(spec, :deadline_at, @cutoff), deadline_reached?])
  end

  defp match_signal(scope, order, reason, categories \\ nil) do
    args = if categories, do: %{"on" => categories}, else: %{}
    assert %{"reason" => ^reason, "signal" => signal} = evaluate(scope, admit(scope, order, args))
    signal
  end

  defp assert_timeout(scope, spec, root, state) do
    assert evaluate(scope, spec, true) == %{
             "work_order_id" => spec.work_order_id,
             "root_item_id" => root,
             "state" => state,
             "reason" => "timeout",
             "signal" => nil
           }
  end

  defp authorize_result(scope, order, payload) do
    invoke(:authorize_result, [scope, order, payload])
  end

  # Resolve the agreed boundary at runtime so the skipped suite compiles on main.
  defp invoke(function, arguments), do: apply(CustomerTools, function, arguments)

  defp json(payload), do: payload |> JSON.encode!() |> JSON.decode!()

  defp person(role) do
    token = role |> AcceptanceFixtures.person() |> AcceptanceFixtures.person_token()
    assert {:ok, scope} = Accounts.authenticate_token(token.token)
    scope
  end

  defp station(scope, revision, group, name) do
    assert {:ok, station} =
             Floors.create_station(scope, revision, %{"group_id" => group, "name" => name})

    station
  end

  defp submit(ctx, customer \\ nil) do
    attrs = %{
      "floor_id" => ctx.floor,
      "title" => "Delivery",
      "request" => "Prepare the delivery",
      "budget_nano" => 10_000
    }

    attrs = if customer, do: Map.put(attrs, "customer_id", customer.subject_id), else: attrs
    assert {:ok, %{id: order, root_item_id: root}} = Work.submit_order(ctx.submitter, attrs)
    %{order: order, root: root, runner: runner(ctx.runtime, root)}
  end

  defp runner(runtime, item) do
    assert {:ok, %{token: token}} = Accounts.mint_runner_token(runtime, item, %{"run" => 1})
    assert {:ok, scope} = Accounts.authenticate_token(token)
    scope
  end

  defp child(runner, parent, station) do
    assert {:ok, %{id: item}} =
             Work.create_child(runner, parent, %{
               "supplying_station_id" => station,
               "title" => "Dependency",
               "request" => "Check the inputs",
               "budget_nano" => 10
             })

    item
  end

  defp act(scope, item, action, args) do
    assert {:ok, result} = Work.act(scope, item, action, args)
    result
  end

  defp question(runner, item, text, wait \\ false) do
    assert {:ok, %{id: id}} = Work.ask_question(runner, item, %{"text" => text, "wait" => wait})
    id
  end

  defp raise_approval(ctx, item) do
    [approval] = raise_approvals(ctx, item, 1)
    approval
  end

  defp approval_ids(ctx, item),
    do: ctx |> raise_approvals(item, 2) |> Enum.map(& &1.id) |> Enum.sort()

  defp raise_approvals(ctx, item, count) do
    runner = runner(ctx.runtime, item)
    assert {:ok, %{epoch: epoch}} = Approvals.get_session(runner, item, %{"run" => "0"})
    session = %{"run" => 0, "runner_session_id" => Ecto.UUID.generate()}

    assert {:ok, _} =
             Approvals.claim_session(runner, item, Map.put(session, "expected_epoch", epoch))

    for _ <- 1..count do
      attrs =
        Map.merge(session, %{
          "request_id" => Ecto.UUID.generate(),
          "tool_name" => "record",
          "title" => "Record delivery",
          "offered_actions" => ["reject", "allow_once"],
          "arguments" => %{"private" => "Do not expose"}
        })

      assert {:ok, :created, approval} = Approvals.raise_request(runner, item, attrs)
      approval
    end
  end

  defp report_waiting(ctx, item) do
    assert {:ok, %{actual: actual}} =
             Work.report_actual(ctx.runtime, item, %{
               "value" => "waiting",
               "waiting_for" => "dependency",
               "reason" => "Waiting for input",
               "run" => 0
             })

    actual
  end

  defp update_item(id, fields), do: Item |> Repo.get!(id) |> change(fields) |> Repo.update!()

  defp event(item, kind) do
    Repo.one!(
      from e in Event,
        where: e.item_id == ^item and e.kind == ^kind,
        order_by: [desc: e.seq],
        limit: 1
    )
  end

  defp set_event_at(seq, at) do
    assert {1, _} = Repo.update_all(from(e in Event, where: e.seq == ^seq), set: [at: at])
  end

  defp set_question_at(id, at) do
    assert {1, _} =
             Repo.update_all(
               from(e in Event,
                 where:
                   e.kind == "question_asked" and fragment("?->>'question_id'", e.detail) == ^id
               ),
               set: [at: at]
             )
  end

  defp ordered_id(n),
    do: "00000000-0000-7000-8000-" <> String.pad_leading(Integer.to_string(n), 12, "0")
end
