defmodule MataraWeb.CustomerMcp.SnapshotTest do
  use Matara.DataCase, async: true

  import Matara.CrossContext, only: [authenticate_token: 1]
  alias Matara.{AcceptanceFixtures, CrossContext, Revisions, WorkProjections}
  alias Matara.Work.Evented
  alias Matara.Work.Views.{WorkItem, WorkItemRunner, WorkItemWanted, WorkOrderHistoryEntry}
  alias MataraWeb.CustomerMcp.Snapshot
  alias MataraWeb.WorkJson

  @early ~U[2026-01-01 00:00:00.000000Z]
  @empty_page %{"data" => [], "next_after" => nil}

  setup do
    Process.put(:projections, WorkProjections.start())
    owner = person(:owner)
    submitter = person(:member)
    {:ok, floor} = CrossContext.create_floor(owner, %{"name" => "Customer snapshot"})
    revision = floor.default_revision_id
    {:ok, %{data: [group]}} = Revisions.list_groups(owner, revision, %{})
    station(owner, revision, group.id, "lead")
    sibling = station(owner, revision, group.id, "documentation")

    {:ok, build_group} =
      Revisions.create_group(owner, revision, %{
        "name" => "delivery",
        "parent_group_id" => group.id
      })

    build = station(owner, revision, build_group.id, "build")
    verify = station(owner, revision, build_group.id, "verify")
    runtime_token = AcceptanceFixtures.runtime_fixture(owner.user)
    {:ok, runtime} = authenticate_token(runtime_token)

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

  test "delegated Asks follow the submitter and nested approvals follow the customer and Owner",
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

    station_ask = ask(child_runner, child, "Confirm the internal release.")
    ask_id = ask(runner, root, "Which release?\nInclude the date.")
    approval_id = grant.id

    assert %{
             "needs_you" => %{
               "asks" => %{"data" => [ask], "next_after" => nil},
               "approval_requests" => @empty_page
             }
           } = snapshot(ctx.submitter, order, %{"limit" => 1})

    assert ask == %{
             "ask_id" => ask_id,
             "work_item_id" => root,
             "asking_station_id" => root_station,
             "regarding_id" => nil,
             "text" => "Which release?\nInclude the date.",
             "asked_to" => %{"kind" => "user", "id" => submitter_id},
             "wait" => false,
             "state" => "open",
             "answer" => nil,
             "answered_by" => nil,
             "answered_at" => nil
           }

    assert %{
             "needs_you" => %{
               "asks" => @empty_page,
               "approval_requests" => %{"data" => [approval], "next_after" => nil}
             }
           } = snapshot(customer, order)

    assert approval == %{
             "approval_request_id" => approval_id,
             "work_item_id" => grandchild,
             "station_id" => ctx.verify,
             "station_name" => "verify",
             "state" => "waiting",
             "raised_at" => DateTime.to_iso8601(grant.raised_at),
             "tool_name" => "record",
             "title" => "Record delivery"
           }

    assert {:ok, {_order, true}} = CrossContext.get_order(admin, order)
    assert {:ok, %{data: items}} = CrossContext.list_items(admin, order, %{})
    assert for({item, true} <- items, do: to_string(item.id)) == [grandchild]
    assert length(items) > 1

    for reader <- [member, admin] do
      payload = snapshot(reader, order)
      refute Map.has_key?(payload, "approval_waiting")

      assert %{
               "work_order_id" => ^order,
               "needs_you" => %{"asks" => @empty_page, "approval_requests" => @empty_page}
             } = payload
    end

    assert %{
             "needs_you" => %{
               "asks" => %{"data" => [%{"ask_id" => ^ask_id}]},
               "approval_requests" => %{"data" => [^approval]}
             }
           } = snapshot(ctx.owner, order, %{"limit" => 1})

    assert {:error, {:forbidden, _}} =
             Evented.answer_ask(member, ask_id, %{"answer" => "May?"})

    assert {:error, {:forbidden, _}} =
             Evented.answer_ask(ctx.owner, station_ask, %{"answer" => "Internal"})

    assert {:ok, %{state: :answered}} =
             Evented.post_answer(ctx.owner, ask_id, %{"answer" => "June 1."})

    assert %{"needs_you" => %{"asks" => @empty_page}} = snapshot(ctx.submitter, order)
  end

  test "collection cursors are exclusive and independent and return fresh root state", ctx do
    %{order: order, root: root, runner: runner} = submit(ctx)
    %{root: other_root, runner: other_runner} = submit(ctx)
    ask(other_runner, other_root, "Which release on the other order?")
    raise_approval(ctx, other_root)
    report_waiting(ctx, child(other_runner, other_root, ctx.build))

    child = child(runner, root, ctx.build)
    child_runner = runner(ctx.runtime, child)
    ask(child_runner, child, "Use the staging release.")

    [first_ask, second_ask] =
      Enum.sort([ask(runner, root, "First"), ask(runner, root, "Second", true)])

    [first_approval, second_approval] = approval_ids(ctx, child)
    sibling = child(runner, root, ctx.sibling)
    [first_trouble, second_trouble] = Enum.sort([child, sibling])
    for item <- [child, sibling], do: report_waiting(ctx, item)

    assert %{
             "state" => "in_handoff",
             "needs_you" => %{
               "asks" => %{
                 "data" => [%{"ask_id" => ^first_ask}],
                 "next_after" => ^first_ask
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

    assert {:ok, _} =
             Evented.answer_ask(ctx.submitter, first_ask, %{"answer" => "First answered"})

    act(ctx.submitter, root, "change_budget", %{"delta_nano" => 5})

    assert %{
             "state" => "in_handoff",
             "budget_nano" => 10_005,
             "needs_you" => %{
               "asks" => %{
                 "data" => [%{"ask_id" => ^second_ask}],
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
               "asks_after" => first_ask,
               "trouble_after" => first_trouble
             })

    assert %{
             "needs_you" => %{
               "asks" => @empty_page,
               "approval_requests" => %{
                 "data" => [%{"approval_request_id" => ^second_approval}],
                 "next_after" => nil
               }
             },
             "trouble" => @empty_page
           } =
             snapshot(ctx.submitter, order, %{
               "limit" => 1,
               "asks_after" => second_ask,
               "approvals_after" => first_approval,
               "trouble_after" => second_trouble
             })

    assert %{"needs_you" => %{"approval_requests" => @empty_page}} =
             snapshot(ctx.submitter, order, %{"approvals_after" => second_approval})

    assert %{
             "trouble" => @empty_page,
             "needs_you" => %{
               "asks" => @empty_page,
               "approval_requests" => @empty_page
             }
           } =
             snapshot(ctx.submitter, order, %{
               "asks_after" => "ask_7zzzzzzzzzzzzzzzzzzzzzzzzz",
               "approvals_after" => "ffffffff-ffff-4fff-bfff-ffffffffffff",
               "trouble_after" => "wi_7zzzzzzzzzzzzzzzzzzzzzzzzz"
             })
  end

  test "trouble finds a grandchild beyond 100 healthy items and paginates all findings per item",
       ctx do
    %{order: order, root: root, runner: runner} = submit(ctx)
    child = child(runner, root, ctx.build)
    grandchild = child(runner(ctx.runtime, child), child, ctx.verify)
    verify = ctx.verify
    %{request_text_id: request_text_id} = Repo.get!(WorkItem, grandchild)

    for n <- 1..101 do
      id = TypeID.from_uuid!("wi", ordered_id(n))

      Repo.insert!(%WorkItem{
        id: id,
        work_order_id: TypeID.from_string!(order),
        parent_id: TypeID.from_string!(root),
        station_id: ctx.build,
        customer_station_id: runner.station_id,
        title: "Healthy",
        request_text_id: request_text_id,
        state: "in_handoff",
        budget_nano: 1
      })

      Repo.insert!(%WorkItemRunner{id: id, work_order_id: TypeID.from_string!(order)})
    end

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

    since = DateTime.to_iso8601(@early)
    silence = %{"since" => since, "run" => 0, "heard_at" => since}

    update_runner(grandchild,
      held: :not_responding,
      silences: 1,
      heard: %{"at" => since, "run" => 0}
    )

    update_wanted(grandchild,
      value: "idle",
      hold: :not_responding,
      hold_detail: nil,
      reason: "held_not_responding",
      detail: "No response",
      since: @early,
      run: 0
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

    assert %{"trouble" => @empty_page} =
             snapshot(ctx.submitter, order, %{"limit" => 1, "trouble_after" => grandchild})

    # Terminal items can retain old projections. A Session alone is not Runtime Actual.
    update_item(grandchild, state: "accepted", ended_at: DateTime.utc_now())
    update_runner(child, session: %{"status" => "waiting", "waiting_for" => "approval"})

    assert %{"trouble" => @empty_page} =
             snapshot(ctx.submitter, order)
  end

  test "crash and Hold are separate findings and a retried image report stays cleared", ctx do
    %{order: order, root: root, runner: runner} = submit(ctx)
    crash = child(runner, root, ctx.build)
    image = child(runner, root, ctx.sibling)

    assert {:ok, %{held_kind: "crashes", actual: actual}} =
             report_actual(ctx.runtime, crash, %{
               "value" => "crashed",
               "crashes" => 3,
               "reason" => "Exited",
               "run" => 1
             })

    assert {:ok, %{held_kind: "image_incompatible"}} =
             report_actual(ctx.runtime, image, %{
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
  end

  test "Viewers read the full current review but only members get the review action", ctx do
    viewer = person(:viewer)
    member = person(:member)
    %{order: order, root: root, runner: runner} = submit(ctx)
    commitment = "Commitment\n" <> String.duplicate("β", 1_100) <> "\nEnd of commitment"
    result = "Review\n" <> String.duplicate("é", 5_100) <> "\nEnd of result"

    act(runner, root, "commit", %{"understanding" => commitment})
    act(runner, root, "return", %{"result" => result})

    assert %{
             "work_order_id" => ^order,
             "root_item_id" => ^root,
             "state" => "in_review",
             "root" => %{
               "commitment" => ^commitment,
               "result" => ^result,
               "attempt" => 1,
               "returned_attempt" => 1
             },
             "needs_you" => %{"root" => nil}
           } = snapshot(viewer, order)

    assert %{"needs_you" => %{"root" => %{"kind" => "review", "work_item_id" => ^root}}} =
             snapshot(member, order)

    assert {:error, {:forbidden, _}} = Evented.act(viewer, root, "accept", %{})

    act(member, root, "reject", %{"reason" => "One more pass"})

    assert %{
             "state" => "in_work",
             "root" => %{"attempt" => 2, "returned_attempt" => 1, "result" => ^result},
             "needs_you" => %{"root" => nil}
           } = snapshot(member, order)
  end

  test "push-back detail and budget cues come only from the root and require a member",
       ctx do
    viewer = person(:viewer)
    %{order: order, root: root, runner: runner} = submit(ctx)
    child = child(runner, root, ctx.build)
    child_runner = runner(ctx.runtime, child)
    act(runner, root, "push_back", %{"reasons" => "First root push-back"})
    act(ctx.submitter, root, "amend", %{"reply" => "First reply"})
    act(runner, root, "push_back", %{"reasons" => "Clarify the\nroot request"})
    act(child_runner, child, "push_back", %{"reasons" => "A later child push-back"})

    assert %WorkOrderHistoryEntry{seq: pushed_back_seq, detail: %{"rounds" => rounds}} =
             event(root, "pushed_back")

    assert %{
             "needs_you" => %{
               "root" => %{
                 "kind" => "push_back",
                 "work_item_id" => ^root,
                 "reasons" => "Clarify the\nroot request",
                 "round" => 2,
                 "rounds" => ^rounds
               }
             }
           } = snapshot(ctx.submitter, order)

    assert %{"needs_you" => %{"root" => nil}} = snapshot(viewer, order)

    assert {1, _} =
             Repo.update_all(from(e in WorkOrderHistoryEntry, where: e.seq == ^pushed_back_seq),
               set: [detail: %{}]
             )

    assert %{
             "needs_you" => %{
               "root" => %{"kind" => "push_back", "reasons" => nil, "round" => 2, "rounds" => nil}
             }
           } = snapshot(ctx.submitter, order)

    act(ctx.submitter, root, "amend", %{"reply" => "Clarified"})
    assert %{"needs_you" => %{"root" => nil}} = snapshot(ctx.submitter, order)

    act(runner, root, "commit", %{"understanding" => "Ready"})

    assert {:ok, %{held_kind: "gave_up"}} =
             report_session(runner, root, %{
               "status" => "gave_up",
               "reason" => "Stuck",
               "run" => 0
             })

    assert {:ok, %{state: "paused", spent_nano: 10_000}} =
             report_spend(runner, root, %{"amount_nano" => 10_000, "model" => "qa"})

    assert %{
             "state" => "paused",
             "budget_nano" => 10_000,
             "spent_nano" => 10_000,
             "needs_you" => %{
               "root" => %{"kind" => "budget", "work_item_id" => ^root}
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

    assert %{"needs_you" => %{"root" => nil}} = snapshot(viewer, order)
  end

  test "the base uses the root aggregate and returns the exact compact projection", ctx do
    %{order: order, root: root, runner: runner} = submit(ctx)
    child = child(runner, root, ctx.build)
    child_runner = runner(ctx.runtime, child)

    assert {:ok, %{spent_nano: 7}} =
             report_spend(child_runner, child, %{"amount_nano" => 7, "model" => "qa"})

    assert {:ok, work_order} = Evented.get_work_order(ctx.submitter, order)
    stored = WorkJson.work_order(work_order)
    assert {:ok, %{profile: profile}} = Evented.get_work_item(ctx.submitter, root)

    assert snapshot(ctx.submitter, order) == %{
             "work_order_id" => order,
             "root_item_id" => root,
             "floor_id" => ctx.floor,
             "revision_id" => stored.revision_id,
             "title" => "Delivery",
             "request" => "Prepare the delivery",
             "acceptance" => nil,
             "created_at" => DateTime.to_iso8601(stored.created_at),
             "submitted_by" => %{"kind" => "person", "id" => ctx.submitter.subject_id},
             "customer_id" => nil,
             "due_on" => nil,
             "state" => "in_handoff",
             "held_kind" => nil,
             "budget_nano" => 10_000,
             "spent_nano" => 7,
             "root" => %{
               "station_id" => runner.station_id,
               "profile" => profile,
               "attempt" => 1,
               "commitment" => nil,
               "result" => nil,
               "returned_attempt" => nil
             },
             "needs_you" => %{
               "root" => nil,
               "asks" => @empty_page,
               "approval_requests" => @empty_page
             },
             "trouble" => @empty_page
           }
  end

  test "the entry refreshes credentials, requires a Person and accepts only Order IDs", ctx do
    %{order: order, root: root, runner: runner} = submit(ctx)
    args = %{"work_order_id" => order}

    for non_person <- [runner, ctx.runtime] do
      assert {:error, :forbidden} = Snapshot.get(non_person, args)
    end

    for id <- [root, Ecto.UUID.generate()] do
      assert {:error, :not_found} = Snapshot.get(ctx.submitter, %{"work_order_id" => id})
    end

    assert {:ok, _} = CrossContext.revoke_token(ctx.owner, ctx.submitter.token_id)
    assert {:error, :unauthenticated} = Snapshot.get(ctx.submitter, args)
  end

  defp snapshot(scope, order, args \\ %{}) do
    WorkProjections.settle(Process.get(:projections))
    assert {:ok, payload} = Snapshot.get(scope, Map.put(args, "work_order_id", order))
    payload |> JSON.encode!() |> JSON.decode!()
  end

  defp person(role) do
    token = role |> AcceptanceFixtures.person() |> AcceptanceFixtures.person_token()
    assert {:ok, scope} = authenticate_token(token.token)
    scope
  end

  defp station(scope, revision, group, name) do
    assert {:ok, station} =
             Revisions.create_station(scope, revision, %{"group_id" => group, "name" => name})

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
    assert {:ok, work_order} = Evented.submit_work_order(ctx.submitter, attrs)
    root = to_string(work_order.root_work_item_id)
    %{order: to_string(work_order.id), root: root, runner: runner(ctx.runtime, root)}
  end

  defp runner(runtime, item) do
    assert {:ok, %{token: token}} = Evented.mint_runner_token(runtime, item, %{"run" => 1})
    assert {:ok, scope} = authenticate_token(token)
    scope
  end

  defp child(runner, parent, station) do
    assert {:ok, %{id: item}} =
             Evented.create_child(runner, parent, %{
               "supplying_station_id" => station,
               "title" => "Dependency",
               "request" => "Check the inputs",
               "budget_nano" => 10
             })

    to_string(item)
  end

  defp act(scope, item, action, args) do
    assert {:ok, result} = Evented.act(scope, item, action, args)
    WorkJson.work_item(result)
  end

  defp report_spend(runner, item, attrs) do
    with {:ok, _state} <- Evented.report_spend(runner, item, attrs),
         {:ok, item} <- Evented.get_work_item(runner, item),
         do: {:ok, WorkJson.work_item(item)}
  end

  defp report_actual(runtime, item, attrs) do
    with {:ok, runner} <- Evented.report_actual(runtime, item, attrs),
         do: {:ok, WorkJson.runner(runner)}
  end

  defp report_session(runner, item, attrs) do
    with {:ok, runner} <- Evented.report_session(runner, item, attrs),
         do: {:ok, WorkJson.runner(runner)}
  end

  defp ask(runner, item, text, wait \\ false) do
    assert {:ok, %{id: id}} = Evented.post_ask(runner, item, %{"text" => text, "wait" => wait})
    to_string(id)
  end

  defp raise_approval(ctx, item) do
    [approval] = raise_approvals(ctx, item, 1)
    approval
  end

  defp approval_ids(ctx, item),
    do: ctx |> raise_approvals(item, 2) |> Enum.map(& &1.id) |> Enum.sort()

  defp raise_approvals(ctx, item, count) do
    runner = runner(ctx.runtime, item)
    assert {:ok, %{epoch: epoch}} = Evented.get_approval_claim(runner, item)
    session = %{"runner_session_id" => Ecto.UUID.generate()}

    assert {:ok, _} =
             Evented.claim_approvals(runner, item, Map.put(session, "expected_epoch", epoch))

    for _ <- 1..count do
      attrs =
        Map.merge(session, %{
          "request_id" => Ecto.UUID.generate(),
          "tool_name" => "record",
          "title" => "Record delivery",
          "offered_actions" => ["reject", "allow_once"],
          "arguments" => %{"private" => "Do not expose"}
        })

      assert {:ok, :created, approval} = Evented.raise_approval_request(runner, item, attrs)
      approval
    end
  end

  defp report_waiting(ctx, item) do
    assert {:ok, %{actual: actual}} =
             report_actual(ctx.runtime, item, %{
               "value" => "waiting",
               "waiting_for" => "dependency",
               "reason" => "Waiting for input",
               "run" => 0
             })

    actual
  end

  defp update_item(id, fields),
    do: WorkItem |> Repo.get!(TypeID.from_string!(id)) |> change(fields) |> Repo.update!()

  defp update_runner(id, fields) do
    %{work_order_id: work_order_id} = item = Repo.get!(WorkItem, TypeID.from_string!(id))

    Repo.insert!(struct(WorkItemRunner, [id: item.id, work_order_id: work_order_id] ++ fields),
      on_conflict: {:replace, Keyword.keys(fields)},
      conflict_target: :id
    )
  end

  defp update_wanted(id, fields),
    do: WorkItemWanted |> Repo.get!(TypeID.from_string!(id)) |> change(fields) |> Repo.update!()

  defp event(item, kind) do
    WorkProjections.settle(Process.get(:projections))
    item = TypeID.from_string!(item)

    Repo.one!(
      from e in WorkOrderHistoryEntry,
        where: e.work_item_id == ^item and e.kind == ^kind,
        order_by: [desc: e.seq],
        limit: 1
    )
  end

  defp ordered_id(n),
    do: "00000000-0000-7000-8000-" <> String.pad_leading(Integer.to_string(n), 12, "0")
end
