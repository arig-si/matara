defmodule Matara.Work.WorkOrderTest do
  use ExUnit.Case, async: true

  alias Matara.Ids
  alias Matara.Input
  alias Matara.Work.Events.AskAnswered
  alias Matara.Work.Events.AskAsked
  alias Matara.Work.Events.AskClosed
  alias Matara.Work.Events.Attachment
  alias Matara.Work.Events.BlockerCleared
  alias Matara.Work.Events.BlockerRaised
  alias Matara.Work.Events.WorkItemAccepted
  alias Matara.Work.Events.WorkItemAmended
  alias Matara.Work.Events.WorkItemBudgetChanged
  alias Matara.Work.Events.WorkItemCancelled
  alias Matara.Work.Events.WorkItemCommitted
  alias Matara.Work.Events.WorkItemCreated
  alias Matara.Work.Events.WorkItemPaused
  alias Matara.Work.Events.WorkItemPushedBack
  alias Matara.Work.Events.WorkItemRejected
  alias Matara.Work.Events.WorkItemResumed
  alias Matara.Work.Events.WorkItemReturned
  alias Matara.Work.Events.WorkItemSpendReported
  alias Matara.Work.Events.WorkOrderCreated
  alias Matara.Work.Events.WorkOrderSubmitted
  alias Matara.Work.Events.WorkPartCreated
  alias Matara.Work.Events.WorkPartUpdated
  alias Matara.Work.WorkOrder
  alias Matara.Work.WorkOrder.Ask
  alias Matara.Work.WorkOrder.WorkItem
  alias Matara.WorkTexts

  @input String.duplicate("a", 64)

  setup do
    params = %{
      floor_id: Ecto.UUID.generate(),
      revision_id: Ecto.UUID.generate(),
      station_id: Ecto.UUID.generate(),
      customer_id: Ecto.UUID.generate(),
      due_on: ~D[2026-12-31],
      title: "Delivery",
      request_text_id: Ecto.UUID.generate(),
      acceptance_text_id: nil,
      budget_nano: 100,
      root_work_item_id: Ids.new_work_item_id(),
      submitted_by_user_id: Ecto.UUID.generate(),
      at: ~U[2026-12-21 10:00:00.000000Z]
    }

    %{params: params, new: %WorkOrder{id: Ids.new_work_order_id()}}
  end

  setup :submit

  defp submit(_ctx) do
    station_id = Ecto.UUID.generate()
    root = Ids.new_work_item_id()

    work_order_id = Ids.new_work_order_id()

    {:ok, events} =
      WorkOrder.submit_work_order(
        %WorkOrder{id: work_order_id},
        WorkTexts.refer(
          %{
            floor_id: Ecto.UUID.generate(),
            revision_id: Ecto.UUID.generate(),
            station_id: station_id,
            customer_id: nil,
            due_on: nil,
            title: "Delivery",
            request: "Prepare the delivery",
            acceptance: "Delivered",
            budget_nano: 100,
            root_work_item_id: root,
            submitted_by_user_id: Ecto.UUID.generate()
          },
          work_order_id
        )
      )

    %{
      work_order: rebuild(%WorkOrder{}, events),
      root: root,
      user_id: Ecto.UUID.generate()
    }
  end

  defp rebuild(work_order, events),
    do: Enum.reduce(events, work_order, &WorkOrder.apply_event(&2, &1))

  defp act(work_order, action, params) do
    with {:ok, events} <-
           apply(WorkOrder, action, [work_order, WorkTexts.refer(params, work_order.id)]),
         do: {:ok, events, rebuild(work_order, events)}
  end

  defp act!(work_order, action, params) do
    {:ok, _events, work_order} = act(work_order, action, params)
    work_order
  end

  defp commit(ctx, work_order \\ nil),
    do: act!(work_order || ctx.work_order, :commit_work_item, commit_params(ctx))

  defp push_back(ctx, work_order, rounds \\ 5),
    do: act!(work_order, :push_back_work_item, push_back_params(ctx, rounds))

  defp return(ctx, work_order), do: act!(work_order, :return_work_item, return_params(ctx))

  defp commit_params(ctx), do: %{work_item_id: ctx.root, understanding: "I will deliver"}

  defp push_back_params(ctx, rounds),
    do: %{work_item_id: ctx.root, reasons: "Which address?", handoff_rounds: rounds}

  defp amend_params(ctx, edits \\ %{}),
    do:
      Map.merge(
        %{
          work_item_id: ctx.root,
          reply: "Home",
          title: nil,
          request: nil,
          acceptance: nil,
          amended_by_user_id: ctx.user_id
        },
        edits
      )

  defp return_params(ctx), do: %{work_item_id: ctx.root, result: "Delivered at home"}

  defp upsert_params(ctx, parts),
    do: %{work_item_id: ctx.root, parts: parts, at: DateTime.utc_now()}

  defp upsert(ctx, work_order, parts),
    do: act(work_order, :upsert_work_parts, upsert_params(ctx, parts))

  defp upsert!(ctx, work_order, parts),
    do: act!(work_order, :upsert_work_parts, upsert_params(ctx, parts))

  defp accept_params(ctx), do: %{work_item_id: ctx.root, accepted_by_user_id: ctx.user_id}

  defp reject_params(ctx),
    do: %{
      work_item_id: ctx.root,
      reason: "It is at the neighbour's",
      rejected_by_user_id: ctx.user_id
    }

  defp item(work_order, ctx), do: work_order.work_items[ctx.root]

  defp text_id(ctx, body), do: WorkTexts.text_id(ctx.work_order.id, body)

  defp rebuild(events), do: Enum.reduce(events, %WorkOrder{}, &WorkOrder.apply_event(&2, &1))

  defp children_tree(_ctx) do
    station_id = Ecto.UUID.generate()
    root = Ids.new_work_item_id()

    work_order_id = Ids.new_work_order_id()

    {:ok, events} =
      WorkOrder.submit_work_order(
        %WorkOrder{id: work_order_id},
        WorkTexts.refer(
          %{
            floor_id: Ecto.UUID.generate(),
            revision_id: Ecto.UUID.generate(),
            station_id: station_id,
            customer_id: nil,
            due_on: nil,
            title: "Delivery",
            request: "Prepare the delivery",
            acceptance: "Delivered",
            budget_nano: 100,
            root_work_item_id: root,
            submitted_by_user_id: Ecto.UUID.generate()
          },
          work_order_id
        )
      )

    %{
      work_order: rebuild(%WorkOrder{}, events),
      root: root,
      station_id: station_id,
      user_id: Ecto.UUID.generate()
    }
  end

  defp child_params(parent_id, edits \\ %{}) do
    Map.merge(
      %{
        work_item_id: parent_id,
        child_work_item_id: Ids.new_work_item_id(),
        station_id: Ecto.UUID.generate(),
        title: "Packing",
        request: "Pack the delivery",
        acceptance: nil,
        budget_nano: 40
      },
      edits
    )
  end

  defp add_child(work_order, parent_id, edits \\ %{}) do
    params = child_params(parent_id, edits)
    work_order = act!(work_order, :create_child_work_item, params)
    {work_order, work_order.work_items[params.child_work_item_id]}
  end

  defp cancel_params(id, reason \\ nil, user_id \\ nil),
    do: %{work_item_id: id, reason: reason, cancelled_by_user_id: user_id}

  defp budget_tree(_ctx) do
    root = Ids.new_work_item_id()
    child = Ids.new_work_item_id()
    grandchild = Ids.new_work_item_id()

    work_order_id = Ids.new_work_order_id()

    {:ok, events} =
      WorkOrder.submit_work_order(
        %WorkOrder{id: work_order_id},
        WorkTexts.refer(
          %{
            floor_id: Ecto.UUID.generate(),
            revision_id: Ecto.UUID.generate(),
            station_id: Ecto.UUID.generate(),
            customer_id: nil,
            due_on: nil,
            title: "Delivery",
            request: "Prepare the delivery",
            acceptance: "Delivered",
            budget_nano: 100,
            root_work_item_id: root,
            submitted_by_user_id: Ecto.UUID.generate()
          },
          work_order_id
        )
      )

    work_order =
      %WorkOrder{}
      |> rebuild(events)
      |> act!(:create_child_work_item, child_params(root, child, 40))
      |> act!(:create_child_work_item, child_params(child, grandchild, 20))

    %{work_order: work_order, root: root, child: child, grandchild: grandchild}
  end

  defp child_params(parent_id, id, budget) do
    %{
      work_item_id: parent_id,
      child_work_item_id: id,
      station_id: Ecto.UUID.generate(),
      title: "Packing",
      request: "Pack the delivery",
      acceptance: nil,
      budget_nano: budget
    }
  end

  defp spend(id, amount, details \\ %{}) do
    Map.merge(
      %{
        work_item_id: id,
        amount_nano: amount,
        input_tokens: nil,
        output_tokens: nil,
        cache_read_tokens: nil,
        cache_write_tokens: nil,
        model: nil,
        estimate: nil
      },
      details
    )
  end

  defp budget(id, delta, user_id \\ nil),
    do: %{work_item_id: id, delta_nano: delta, changed_by_user_id: user_id}

  defp budget_commit(work_order, id),
    do: act!(work_order, :commit_work_item, %{work_item_id: id, understanding: "I will"})

  defp budget_item(work_order, id), do: work_order.work_items[id]

  defp paused_tree(_ctx) do
    parent = Ids.new_work_item_id()
    child = Ids.new_work_item_id()

    work_order_id = Ids.new_work_order_id()

    {:ok, events} =
      WorkOrder.submit_work_order(
        %WorkOrder{id: work_order_id},
        WorkTexts.refer(
          %{
            floor_id: Ecto.UUID.generate(),
            revision_id: Ecto.UUID.generate(),
            station_id: Ecto.UUID.generate(),
            customer_id: nil,
            due_on: nil,
            title: "Delivery",
            request: "Prepare the delivery",
            acceptance: "Delivered",
            budget_nano: 100,
            root_work_item_id: parent,
            submitted_by_user_id: Ecto.UUID.generate()
          },
          work_order_id
        )
      )

    work_order =
      %WorkOrder{}
      |> rebuild(events)
      |> paused_commit(parent)
      |> act!(:create_child_work_item, %{
        work_item_id: parent,
        child_work_item_id: child,
        station_id: Ecto.UUID.generate(),
        title: "Packing",
        request: "Pack the delivery",
        acceptance: nil,
        budget_nano: 40
      })

    %{work_order: work_order, parent: parent, child: child}
  end

  defp paused_commit(work_order, id),
    do: act!(work_order, :commit_work_item, %{work_item_id: id, understanding: "I will"})

  defp paused_push_back(work_order, id) do
    act!(work_order, :push_back_work_item, %{
      work_item_id: id,
      reasons: "Which box?",
      handoff_rounds: 3
    })
  end

  defp paused_return(work_order, id) do
    work_order
    |> paused_commit(id)
    |> act!(:return_work_item, %{work_item_id: id, result: "Done"})
  end

  defp pause(work_order, id) do
    work_order =
      act!(work_order, :report_spend, paused_spend(id, work_order.work_items[id].budget_nano))

    %{state: :paused} = work_order.work_items[id]
    work_order
  end

  defp paused_spend(id, amount) do
    %{
      work_item_id: id,
      amount_nano: amount,
      input_tokens: nil,
      output_tokens: nil,
      cache_read_tokens: nil,
      cache_write_tokens: nil,
      model: nil,
      estimate: nil
    }
  end

  defp amend(id) do
    %{
      work_item_id: id,
      reply: "The small box",
      title: nil,
      request: nil,
      acceptance: nil,
      amended_by_user_id: nil
    }
  end

  defp accept(id), do: %{work_item_id: id, accepted_by_user_id: nil}

  defp reject(id), do: %{work_item_id: id, reason: "Wrong box", rejected_by_user_id: nil}

  defp cancel(id), do: %{work_item_id: id, reason: nil, cancelled_by_user_id: nil}

  defp paused_budget(id, delta),
    do: %{work_item_id: id, delta_nano: delta, changed_by_user_id: nil}

  defp ask(id, ask_to) do
    %{
      work_item_id: id,
      ask_to: ask_to,
      ask_id: Ids.new_ask_id(),
      text: "Which door?",
      wait: false,
      regarding_id: nil,
      asked_at: DateTime.utc_now()
    }
  end

  defp answer(ask_id), do: answer_params(ask_id)

  defp paused_refusal(id) do
    {:error,
     {:rule,
      "Work Item #{id} is paused because its budget ran out. Its customer must raise its budget above its current spend before you can make changes."}}
  end

  defp asks_tree(_ctx) do
    station_id = Ecto.UUID.generate()
    root = Ids.new_work_item_id()
    submitted_by = Ecto.UUID.generate()

    work_order_id = Ids.new_work_order_id()

    {:ok, events} =
      WorkOrder.submit_work_order(
        %WorkOrder{id: work_order_id},
        WorkTexts.refer(
          %{
            floor_id: Ecto.UUID.generate(),
            revision_id: Ecto.UUID.generate(),
            station_id: station_id,
            customer_id: nil,
            due_on: nil,
            title: "Delivery",
            request: "Prepare the delivery",
            acceptance: "Delivered",
            budget_nano: 100,
            root_work_item_id: root,
            submitted_by_user_id: submitted_by
          },
          work_order_id
        )
      )

    work_order = rebuild(%WorkOrder{}, events)
    child = Ids.new_work_item_id()
    child_station = Ecto.UUID.generate()

    work_order =
      act!(work_order, :create_child_work_item, %{
        work_item_id: root,
        child_work_item_id: child,
        station_id: child_station,
        title: "Packing",
        request: "Pack the delivery",
        acceptance: nil,
        budget_nano: 40
      })

    %{
      work_order: work_order,
      root: root,
      child: child,
      station_id: station_id,
      child_station: child_station,
      submitted_by: submitted_by
    }
  end

  defp ask_params(work_item_id, ask_to, edits \\ %{}) do
    Map.merge(
      %{
        work_item_id: work_item_id,
        ask_to: ask_to,
        ask_id: Ids.new_ask_id(),
        text: "Which door?",
        wait: false,
        regarding_id: nil,
        asked_at: DateTime.utc_now()
      },
      edits
    )
  end

  defp add_ask(work_order, work_item_id, ask_to, edits \\ %{}) do
    params = ask_params(work_item_id, ask_to, edits)
    {act!(work_order, :ask, params), params.ask_id}
  end

  defp answer_params(ask_id, user_id \\ nil) do
    %{
      ask_id: ask_id,
      answer: "The back door",
      answered_by_user_id: user_id,
      answered_at: DateTime.utc_now()
    }
  end

  defp attachments_tree(_ctx) do
    root = Ids.new_work_item_id()
    work_order_id = Ids.new_work_order_id()

    {:ok, events} =
      WorkOrder.submit_work_order(
        %WorkOrder{id: work_order_id},
        WorkTexts.refer(
          %{
            floor_id: Ecto.UUID.generate(),
            revision_id: Ecto.UUID.generate(),
            station_id: Ecto.UUID.generate(),
            customer_id: nil,
            due_on: nil,
            title: "Delivery",
            request: "Prepare the delivery",
            acceptance: nil,
            budget_nano: 100,
            root_work_item_id: root,
            submitted_by_user_id: Ecto.UUID.generate(),
            attachments: [file("Address", @input), url("Map", "https://example.com/map")]
          },
          work_order_id
        )
      )

    %{work_order: rebuild(%WorkOrder{}, events), events: events, root: root}
  end

  defp file(label, sha256), do: %Attachment{label: label, file_sha256: sha256}

  defp url(label, url), do: %Attachment{label: label, url: url}

  defp put_state(work_order, id, state), do: put_in(work_order.work_items[id].state, state)

  describe "submit_work_order/2" do
    test "creates and submits the Work Order with its root Work Item", %{params: p, new: new} do
      id = new.id
      root = p.root_work_item_id
      user = p.submitted_by_user_id
      request = p.request_text_id

      assert {:ok,
              [
                %WorkOrderCreated{
                  work_order_id: ^id,
                  floor_id: floor,
                  revision_id: revision,
                  customer_id: customer,
                  due_on: ~D[2026-12-31]
                },
                %WorkOrderSubmitted{
                  work_order_id: ^id,
                  root_work_item_id: ^root,
                  submitted_by_user_id: ^user
                },
                %WorkItemCreated{
                  work_item_id: ^root,
                  work_order_id: ^id,
                  station_id: station,
                  title: "Delivery",
                  request_text_id: ^request,
                  acceptance_text_id: nil,
                  budget_nano: 100,
                  created_at: ~U[2026-12-21 10:00:00.000000Z]
                }
              ]} = WorkOrder.submit_work_order(new, p)

      assert {floor, revision, customer, station} ==
               {p.floor_id, p.revision_id, p.customer_id, p.station_id}
    end

    test "refuses a Work Order that already exists", %{params: params, new: new} do
      {:ok, events} = WorkOrder.submit_work_order(new, params)
      submitted = rebuild(events)
      created = rebuild(Enum.take(events, 1))

      assert {:error, {:conflict, "the Work Order is not new"}} =
               WorkOrder.submit_work_order(submitted, params)

      assert {:error, {:conflict, "the Work Order is not new"}} =
               WorkOrder.submit_work_order(created, params)
    end

    test "the root Work Item starts in handoff on its first attempt", ctx do
      root = ctx.root

      assert %WorkItem{id: ^root, state: :in_handoff, attempt: 1, push_back_count: 0} =
               item(ctx.work_order, ctx)
    end
  end

  describe "apply_event/2" do
    test "rebuilds the submitted Work Order from its events", %{params: params, new: new} do
      {:ok, events} = WorkOrder.submit_work_order(new, params)
      root = params.root_work_item_id

      assert %WorkOrder{
               status: :submitted,
               root_work_item_id: ^root,
               due_on: ~D[2026-12-31],
               work_items: %{^root => %{id: ^root, title: "Delivery", budget_nano: 100}}
             } = work_order = rebuild(events)

      assert work_order.id == new.id
      assert work_order.floor_id == params.floor_id
      assert work_order.submitted_by_user_id == params.submitted_by_user_id
    end
  end

  describe "commit_work_item/2" do
    test "commits the Work Item during handoff", ctx do
      root = ctx.root
      understanding = text_id(ctx, "I will deliver")

      assert {:ok,
              [%WorkItemCommitted{work_item_id: ^root, understanding_text_id: ^understanding}],
              work_order} =
               act(ctx.work_order, :commit_work_item, commit_params(ctx))

      assert %WorkItem{state: :in_work} = item(work_order, ctx)
    end

    test "is refused for a Work Item that is not in the Work Order", ctx do
      id = Ids.new_work_item_id()

      assert {:error, {:not_found, message}} =
               act(
                 ctx.work_order,
                 :commit_work_item,
                 %{commit_params(ctx) | work_item_id: id}
               )

      assert message == "Work Item #{id} is not in this Work Order"
    end
  end

  describe "push_back_work_item/2" do
    test "pushes back and counts the round", ctx do
      reasons = text_id(ctx, "Which address?")

      assert {:ok, [%WorkItemPushedBack{reasons_text_id: ^reasons, round: 1, rounds: 2}],
              work_order} =
               act(ctx.work_order, :push_back_work_item, push_back_params(ctx, 2))

      assert %WorkItem{state: :pushed_back, push_back_count: 1} = item(work_order, ctx)
    end

    test "is refused once every round is used", ctx do
      work_order =
        ctx.work_order
        |> then(&push_back(ctx, &1, 1))
        |> act!(:amend_work_item, amend_params(ctx))

      assert {:error, {:rule, message}} =
               act(work_order, :push_back_work_item, push_back_params(ctx, 1))

      assert message ==
               "You have used all 1 rounds of push back on Work Item #{ctx.root}. Disagree and commit with commit_work_item."

      assert {:ok, _events, _work_order} =
               act(work_order, :commit_work_item, commit_params(ctx))
    end
  end

  describe "amend_work_item/2" do
    test "answers a push back with the changes that differ and keeps the rounds", ctx do
      work_order = push_back(ctx, ctx.work_order)
      edits = %{title: "Delivery home", request: "Prepare the delivery", acceptance: ""}
      user_id = ctx.user_id

      [reply, request, acceptance] =
        Enum.map(["Home", "Prepare the delivery", ""], &text_id(ctx, &1))

      assert {:ok,
              [
                %WorkItemAmended{
                  reply_text_id: ^reply,
                  title: "Delivery home",
                  request_text_id: nil,
                  acceptance_text_id: ^acceptance,
                  rounds_reset: false,
                  amended_by_user_id: ^user_id
                }
              ], work_order} =
               act(work_order, :amend_work_item, amend_params(ctx, edits))

      assert %WorkItem{
               state: :in_handoff,
               title: "Delivery home",
               request_text_id: ^request,
               acceptance_text_id: ^acceptance,
               push_back_count: 1
             } = item(work_order, ctx)
    end

    test "sends work in progress back to handoff and resets the rounds", ctx do
      work_order =
        ctx.work_order
        |> then(&push_back(ctx, &1))
        |> act!(:amend_work_item, amend_params(ctx))

      work_order = commit(ctx, work_order)

      assert {:ok, [%WorkItemAmended{rounds_reset: true}], work_order} =
               act(work_order, :amend_work_item, amend_params(ctx))

      assert %WorkItem{state: :in_handoff, push_back_count: 0} =
               item(work_order, ctx)
    end
  end

  describe "return_work_item/2" do
    test "returns the result of the current attempt for review", ctx do
      result = text_id(ctx, "Delivered at home")

      assert {:ok, [%WorkItemReturned{result_text_id: ^result, attempt: 1}], work_order} =
               act(commit(ctx), :return_work_item, return_params(ctx))

      assert %WorkItem{state: :in_review, returned_attempt: 1} =
               item(work_order, ctx)
    end

    test "is refused until every Work Part is done or cancelled", ctx do
      work_order =
        upsert!(ctx, commit(ctx), [
          %{key: "core", title: "Prove the core idea", state: :started},
          %{key: "build", title: "Build on it"},
          %{key: "docs", title: "Document it"}
        ])

      assert {:error, {:rule, "Work Parts core, build and docs are not done or cancelled." <> _}} =
               act(work_order, :return_work_item, return_params(ctx))

      work_order =
        upsert!(ctx, work_order, [
          %{key: "core", state: :done},
          %{key: "build", state: :cancelled},
          %{key: "docs", state: :done}
        ])

      assert {:ok, [%WorkItemReturned{}], _} =
               act(work_order, :return_work_item, return_params(ctx))
    end
  end

  describe "upsert_work_parts/2" do
    test "creates the parts of a new key as planned, in the order given", ctx do
      %{root: root, work_order: %{id: work_order_id}} = ctx
      at = ~U[2026-12-24 10:00:00.000000Z]

      parts = [
        %{key: "build", title: "Build on it", depends_on: ["core"]},
        %{key: "core", title: "Prove the core idea"}
      ]

      assert {:ok,
              [
                %WorkPartCreated{
                  work_item_id: ^root,
                  work_order_id: ^work_order_id,
                  key: "build",
                  title: "Build on it",
                  depends_on: ["core"],
                  position: 0,
                  created_at: ^at
                },
                %WorkPartCreated{key: "core", depends_on: [], position: 1}
              ], work_order} =
               act(ctx.work_order, :upsert_work_parts, %{upsert_params(ctx, parts) | at: at})

      assert [%{key: "build", state: :planned}, %{key: "core", state: :planned}] =
               work_order.work_parts[root]
    end

    test "marks a new part that comes with a state", ctx do
      assert {:ok,
              [
                %WorkPartCreated{key: "core"},
                %WorkPartUpdated{key: "core", state: :started, title: nil, depends_on: nil}
              ], _} =
               upsert(ctx, ctx.work_order, [%{key: "core", title: "Core", state: :started}])
    end

    test "records only what changed, and nothing when nothing did", ctx do
      work_order =
        upsert!(ctx, ctx.work_order, [
          %{key: "core", title: "Core"},
          %{key: "build", title: "Build", depends_on: ["core"]}
        ])

      at = ~U[2026-12-24 11:00:00.000000Z]
      parts = [%{key: "core", title: "Core", state: :done}, %{key: "build", title: "Build"}]

      assert {:ok,
              [
                %WorkPartUpdated{
                  key: "core",
                  state: :done,
                  title: nil,
                  depends_on: nil,
                  updated_at: ^at
                }
              ], work_order} =
               act(work_order, :upsert_work_parts, %{upsert_params(ctx, parts) | at: at})

      assert {:ok, [%WorkPartUpdated{key: "build", depends_on: []}], _} =
               upsert(ctx, work_order, [%{key: "build", depends_on: []}])
    end

    test "changes a part from any state to any other", ctx do
      states = [:started, :done, :planned, :cancelled, :started]
      work_order = upsert!(ctx, ctx.work_order, [%{key: "core", title: "Core"}])

      for state <- states, reduce: work_order do
        work_order ->
          work_order = upsert!(ctx, work_order, [%{key: "core", state: state}])
          assert [%{state: ^state}] = work_order.work_parts[ctx.root]
          work_order
      end
    end

    test "refuses a new key without a title", ctx do
      assert {:error, {:rule, "Work Part core is new, so it needs a title."}} =
               upsert(ctx, ctx.work_order, [%{key: "core", state: :done}])
    end

    test "refuses dependencies on an unknown key or in a loop", ctx do
      work_order =
        upsert!(ctx, ctx.work_order, [
          %{key: "core", title: "Core"},
          %{key: "build", title: "Build", depends_on: ["core"]}
        ])

      for key <- ["docs", "build"] do
        assert {:error, {:rule, _}} =
                 upsert(ctx, work_order, [%{key: "core", depends_on: [key]}])
      end
    end

    test "is allowed only in handoff, pushed back or in work", ctx do
      parts = [%{key: "core", title: "Core"}]

      for state <- [:in_handoff, :pushed_back, :in_work],
          do:
            assert({:ok, [_], _} = upsert(ctx, put_state(ctx.work_order, ctx.root, state), parts))

      for state <- [:paused, :in_review, :accepted, :cancelled],
          do:
            assert(
              {:error, {:rule, _}} =
                upsert(ctx, put_state(ctx.work_order, ctx.root, state), parts)
            )
    end
  end

  describe "accept_work_item/2" do
    test "accepts the returned result", ctx do
      user_id = ctx.user_id

      assert {:ok, [%WorkItemAccepted{attempt: 1, accepted_by_user_id: ^user_id}], work_order} =
               act(
                 return(ctx, commit(ctx)),
                 :accept_work_item,
                 accept_params(ctx)
               )

      assert %WorkItem{state: :accepted} = item(work_order, ctx)
    end
  end

  describe "reject_work_item/2" do
    test "rejects the attempt and starts the next one", ctx do
      reason = text_id(ctx, "It is at the neighbour's")

      assert {:ok, [%WorkItemRejected{reason_text_id: ^reason, attempt: 1}], work_order} =
               act(return(ctx, commit(ctx)), :reject_work_item, reject_params(ctx))

      assert %WorkItem{state: :in_work, attempt: 2} = item(work_order, ctx)

      assert {:ok, [%WorkItemReturned{attempt: 2}], work_order} =
               act(work_order, :return_work_item, return_params(ctx))

      assert %WorkItem{state: :in_review, returned_attempt: 2} = item(work_order, ctx)
    end
  end

  describe "submit_work_order/2 with attachments" do
    setup :attachments_tree

    test "the root Work Item's event refers to what the member attached", %{events: events} do
      assert [_, _, %WorkItemCreated{attachments: attachments}] = events

      assert attachments == [
               %Attachment{label: "Address", file_sha256: @input},
               %Attachment{label: "Map", url: "https://example.com/map"}
             ]
    end
  end

  describe "create_child_work_item/2" do
    setup :children_tree

    test "creates a child Work Item for another Station in handoff", ctx do
      params = child_params(ctx.root)
      %{child_work_item_id: child, station_id: station_id} = params
      {root, parent_station} = {ctx.root, ctx.station_id}
      wo_id = ctx.work_order.id
      request = WorkTexts.text_id(wo_id, "Pack the delivery")

      assert {:ok,
              [
                %WorkItemCreated{
                  work_item_id: ^child,
                  work_order_id: ^wo_id,
                  parent_id: ^root,
                  station_id: ^station_id,
                  customer_station_id: ^parent_station,
                  title: "Packing",
                  request_text_id: ^request,
                  acceptance_text_id: nil,
                  budget_nano: 40
                }
              ], work_order} = act(ctx.work_order, :create_child_work_item, params)

      assert %WorkItem{
               parent_id: ^root,
               customer_station_id: ^parent_station,
               state: :in_handoff,
               attempt: 1
             } = work_order.work_items[child]
    end

    test "creates a grandchild under a child", ctx do
      {work_order, child} = add_child(ctx.work_order, ctx.root)
      child_id = child.id
      child_station = child.station_id

      assert {:ok, [%WorkItemCreated{parent_id: ^child_id, customer_station_id: ^child_station}],
              _work_order} =
               act(
                 work_order,
                 :create_child_work_item,
                 child_params(child.id, %{budget_nano: 40})
               )
    end
  end

  describe "the budget of a child" do
    setup :children_tree

    test "may take all of the parent's unallocated budget", ctx do
      {work_order, _} = add_child(ctx.work_order, ctx.root, %{budget_nano: 60})

      assert {:ok, [%WorkItemCreated{budget_nano: 40}], _} =
               act(
                 work_order,
                 :create_child_work_item,
                 child_params(ctx.root, %{budget_nano: 40})
               )
    end

    test "must fit in the budget its open siblings leave", ctx do
      {work_order, _} = add_child(ctx.work_order, ctx.root, %{budget_nano: 60})

      assert {:error, {:rule, message}} =
               act(
                 work_order,
                 :create_child_work_item,
                 child_params(ctx.root, %{budget_nano: 41})
               )

      assert message =~ "is more than your unallocated budget of"
      assert message =~ "held by your open items"
    end

    test "is not held by accepted or cancelled siblings", ctx do
      {work_order, first} = add_child(ctx.work_order, ctx.root, %{budget_nano: 60})
      {work_order, second} = add_child(work_order, ctx.root, %{budget_nano: 40})

      work_order =
        work_order
        |> put_state(first.id, :accepted)
        |> put_state(second.id, :cancelled)

      assert {:ok, [%WorkItemCreated{budget_nano: 100}], _} =
               act(
                 work_order,
                 :create_child_work_item,
                 child_params(ctx.root, %{budget_nano: 100})
               )
    end

    test "is not held by grandchildren", ctx do
      {work_order, child} = add_child(ctx.work_order, ctx.root, %{budget_nano: 50})

      {work_order, _} =
        add_child(work_order, child.id, %{budget_nano: 50})

      assert {:ok, [%WorkItemCreated{budget_nano: 50}], _} =
               act(
                 work_order,
                 :create_child_work_item,
                 child_params(ctx.root, %{budget_nano: 50})
               )
    end
  end

  describe "accept_work_item/2 with Work Items below" do
    setup :children_tree

    setup ctx do
      {work_order, a} = add_child(ctx.work_order, ctx.root, %{budget_nano: 30})
      {work_order, b} = add_child(work_order, ctx.root, %{budget_nano: 30})
      {work_order, a1} = add_child(work_order, a.id, %{budget_nano: 10})
      {work_order, a2} = add_child(work_order, a.id, %{budget_nano: 10})

      %{work_order: work_order, a: a.id, b: b.id, a1: a1.id, a2: a2.id}
    end

    test "accepts those that returned a result and cancels the rest", ctx do
      {root, a, b, a1, a2} = {ctx.root, ctx.a, ctx.b, ctx.a1, ctx.a2}
      user_id = ctx.user_id

      work_order =
        ctx.work_order
        |> put_state(root, :in_review)
        |> put_state(a, :in_review)
        |> put_state(b, :pushed_back)
        |> put_state(a2, :in_work)

      assert {:ok, events, work_order} =
               act(work_order, :accept_work_item, %{
                 work_item_id: root,
                 accepted_by_user_id: user_id
               })

      assert [
               %WorkItemAccepted{work_item_id: ^root},
               %WorkItemAccepted{work_item_id: ^a, accepted_by_user_id: ^user_id},
               %WorkItemCancelled{work_item_id: ^a1},
               %WorkItemCancelled{work_item_id: ^a2},
               %WorkItemCancelled{work_item_id: ^b}
             ] = events

      [_root, _a | cancelled] = events

      for event <- cancelled do
        assert %WorkItemCancelled{
                 cancelled_with: ^root,
                 reason_text_id: nil,
                 cancelled_by_user_id: ^user_id
               } = event
      end

      for id <- [root, a], do: assert(%{state: :accepted} = work_order.work_items[id])
      for id <- [a1, a2, b], do: assert(%{state: :cancelled} = work_order.work_items[id])
    end

    test "accepts a returned grandchild and leaves ended Work Items alone", ctx do
      {a, a1, a2} = {ctx.a, ctx.a1, ctx.a2}

      work_order =
        ctx.work_order
        |> put_state(a, :in_review)
        |> put_state(a1, :in_review)
        |> put_state(a2, :cancelled)

      assert {:ok, events, work_order} =
               act(work_order, :accept_work_item, %{work_item_id: a, accepted_by_user_id: nil})

      station_id = ctx.station_id

      assert [
               %WorkItemAccepted{work_item_id: ^a, accepted_by_station_id: ^station_id},
               %WorkItemAccepted{work_item_id: ^a1, accepted_by_station_id: ^station_id}
             ] = events

      assert %{state: :in_handoff} = work_order.work_items[ctx.root]
      assert %{state: :in_handoff} = work_order.work_items[ctx.b]
    end
  end

  describe "cancel_work_item/2" do
    setup :children_tree

    setup ctx do
      {work_order, a} = add_child(ctx.work_order, ctx.root, %{budget_nano: 30})
      {work_order, b} = add_child(work_order, ctx.root, %{budget_nano: 30})
      {work_order, a1} = add_child(work_order, a.id, %{budget_nano: 10})
      {work_order, a2} = add_child(work_order, a.id, %{budget_nano: 10})
      {work_order, a2x} = add_child(work_order, a2.id, %{budget_nano: 5})

      %{work_order: work_order, a: a.id, b: b.id, a1: a1.id, a2: a2.id, a2x: a2x.id}
    end

    test "cancels the Work Item and every open one below it, one event each", ctx do
      work_order = put_state(ctx.work_order, ctx.a1, :accepted)
      {root, a, b, a2, a2x} = {ctx.root, ctx.a, ctx.b, ctx.a2, ctx.a2x}
      user_id = ctx.user_id
      reason = WorkTexts.text_id(work_order.id, "Not needed")

      assert {:ok, events, work_order} =
               act(work_order, :cancel_work_item, cancel_params(root, "Not needed", user_id))

      assert [
               %WorkItemCancelled{work_item_id: ^root},
               %WorkItemCancelled{work_item_id: ^a},
               %WorkItemCancelled{work_item_id: ^a2},
               %WorkItemCancelled{work_item_id: ^a2x},
               %WorkItemCancelled{work_item_id: ^b}
             ] = events

      for event <- events do
        assert %WorkItemCancelled{
                 cancelled_with: ^root,
                 reason_text_id: ^reason,
                 cancelled_by_user_id: ^user_id
               } = event
      end

      assert %{state: :accepted} = work_order.work_items[ctx.a1]

      for id <- [root, a, b, a2, a2x],
          do: assert(%{state: :cancelled} = work_order.work_items[id])
    end

    test "cancels a child and leaves the rest", ctx do
      a = ctx.a
      a_item = ctx.work_order.work_items[a]

      assert {:ok, events, work_order} =
               act(ctx.work_order, :cancel_work_item, cancel_params(a))

      assert Enum.map(events, & &1.work_item_id) == [a, ctx.a1, ctx.a2, ctx.a2x]
      assert Enum.all?(events, &match?(%{cancelled_with: ^a, cancelled_by_user_id: nil}, &1))
      assert %{state: :in_handoff} = work_order.work_items[ctx.root]
      assert %{state: :in_handoff} = work_order.work_items[ctx.b]
      assert a_item.customer_station_id == ctx.station_id
    end

    test "frees the budget the cancelled children held", ctx do
      work_order = act!(ctx.work_order, :cancel_work_item, cancel_params(ctx.a))

      assert {:ok, [%WorkItemCreated{budget_nano: 70}], _} =
               act(
                 work_order,
                 :create_child_work_item,
                 child_params(ctx.root, %{budget_nano: 70})
               )
    end
  end

  describe "the Station that acted" do
    setup :children_tree

    setup ctx do
      {work_order, child} = add_child(ctx.work_order, ctx.root)
      %{work_order: work_order, child: child}
    end

    test "is the supplying Station when its Worker acts", ctx do
      station_id = ctx.station_id

      assert {:ok, [%WorkItemPushedBack{pushed_back_by_station_id: ^station_id}], _} =
               act(ctx.work_order, :push_back_work_item, push_back_params(ctx, 2))

      assert {:ok, [%WorkItemCommitted{committed_by_station_id: ^station_id}], work_order} =
               act(ctx.work_order, :commit_work_item, commit_params(ctx))

      assert {:ok, [%WorkItemReturned{returned_by_station_id: ^station_id}], _} =
               act(work_order, :return_work_item, return_params(ctx))
    end

    test "is the customer Station when no user acts", ctx do
      %{station_id: station_id, child: %{id: id}} = ctx
      in_review = put_state(ctx.work_order, id, :in_review)

      pushed_back = put_state(ctx.work_order, id, :pushed_back)

      assert {:ok, [%WorkItemAmended{amended_by_station_id: ^station_id}], _} =
               act(pushed_back, :amend_work_item, %{
                 amend_params(ctx)
                 | work_item_id: id,
                   amended_by_user_id: nil
               })

      assert {:ok, [%WorkItemAccepted{accepted_by_station_id: ^station_id} | _], _} =
               act(in_review, :accept_work_item, %{work_item_id: id, accepted_by_user_id: nil})

      assert {:ok, [%WorkItemRejected{rejected_by_station_id: ^station_id} | _], _} =
               act(in_review, :reject_work_item, %{
                 work_item_id: id,
                 reason: "Not packed",
                 rejected_by_user_id: nil
               })

      assert {:ok, [%WorkItemBudgetChanged{changed_by_station_id: ^station_id} | _], _} =
               act(ctx.work_order, :change_budget, %{
                 work_item_id: id,
                 delta_nano: 1,
                 changed_by_user_id: nil
               })
    end

    test "is the customer Station of the Work Item a cancellation started at", ctx do
      %{station_id: station_id, child: %{id: id}} = ctx
      {work_order, _grandchild} = add_child(ctx.work_order, id, %{budget_nano: 10})

      assert {:ok, [first, second], _} = act(work_order, :cancel_work_item, cancel_params(id))
      assert %WorkItemCancelled{cancelled_by_station_id: ^station_id} = first
      assert %WorkItemCancelled{cancelled_by_station_id: ^station_id} = second
    end

    test "is no Station when a user acts", ctx do
      assert {:ok, [%WorkItemAmended{amended_by_station_id: nil}], _} =
               ctx.work_order
               |> put_state(ctx.root, :pushed_back)
               |> act(:amend_work_item, amend_params(ctx))

      assert {:ok, [%WorkItemCancelled{cancelled_by_station_id: nil} | _], _} =
               act(
                 ctx.work_order,
                 :cancel_work_item,
                 cancel_params(ctx.root, nil, ctx.user_id)
               )
    end

    test "comes with the time of the action", ctx do
      at = ~U[2026-12-21 10:00:00.000000Z]
      root = ctx.root
      timed = &Map.put(&1, :at, at)
      in_state = &put_state(ctx.work_order, root, &1)

      assert {:ok, [%WorkItemPushedBack{pushed_back_at: ^at}], _} =
               act(ctx.work_order, :push_back_work_item, timed.(push_back_params(ctx, 2)))

      assert {:ok, [%WorkItemAmended{amended_at: ^at}], _} =
               act(in_state.(:pushed_back), :amend_work_item, timed.(amend_params(ctx)))

      assert {:ok, [%WorkItemReturned{returned_at: ^at}], _} =
               act(in_state.(:in_work), :return_work_item, timed.(return_params(ctx)))

      assert {:ok, [%WorkItemRejected{rejected_at: ^at} | _], _} =
               act(in_state.(:in_review), :reject_work_item, timed.(reject_params(ctx)))

      assert {:ok, [_spent, %WorkItemPaused{paused_at: ^at}], paused} =
               act(in_state.(:in_work), :report_spend, timed.(spend(root, 150)))

      assert {:ok, [_changed, %WorkItemResumed{resumed_at: ^at}], _} =
               act(paused, :change_budget, %{
                 work_item_id: root,
                 delta_nano: 100,
                 changed_by_user_id: ctx.user_id,
                 at: at
               })
    end

    test "is on a Blocker's events", ctx do
      %{station_id: customer_station_id, child: %{id: id, station_id: station_id}} = ctx
      blocker_id = Ids.new_blocker_id()
      work_order = act!(ctx.work_order, :assign_worker, %{work_item_id: id, worker: "packer"})

      assert {:ok, [%BlockerRaised{raised_by_station_id: ^station_id} = raised]} =
               WorkOrder.raise_blocker(work_order, %{
                 blocker_id: blocker_id,
                 work_item_id: id,
                 reason: "needs_access",
                 detail: nil,
                 raised_by: "packer",
                 raised_at: DateTime.utc_now()
               })

      work_order = rebuild(work_order, [raised])

      clear = %{
        blocker_id: blocker_id,
        work_item_id: id,
        reason: nil,
        cleared_by_user_id: nil,
        cleared_by: "packer",
        cleared_at: DateTime.utc_now()
      }

      assert {:ok, [%BlockerCleared{cleared_by_station_id: ^station_id}], _} =
               act(work_order, :clear_blocker, clear)

      assert {:ok, [%BlockerCleared{cleared_by_station_id: ^customer_station_id}], _} =
               act(work_order, :clear_blocker, %{clear | cleared_by: "lead"})

      assert {:ok, [%BlockerCleared{cleared_by_station_id: nil}], _} =
               act(work_order, :clear_blocker, %{clear | cleared_by: nil})

      assert {:ok, [%BlockerCleared{cleared_by_station_id: nil}], _} =
               act(work_order, :clear_blocker, %{clear | cleared_by_user_id: ctx.user_id})
    end
  end

  describe "report_spend/2" do
    setup :budget_tree

    test "counts the spend for the Work Item and every Work Item above it", ctx do
      {grandchild, wo_id} = {ctx.grandchild, ctx.work_order.id}

      details = %{
        input_tokens: 10,
        output_tokens: 20,
        cache_read_tokens: 30,
        cache_write_tokens: 40,
        model: "claude",
        estimate: true
      }

      assert {:ok,
              [
                %WorkItemSpendReported{
                  work_item_id: ^grandchild,
                  work_order_id: ^wo_id,
                  amount_nano: 7,
                  input_tokens: 10,
                  output_tokens: 20,
                  cache_read_tokens: 30,
                  cache_write_tokens: 40,
                  model: "claude",
                  estimate: true
                }
              ], work_order} = act(ctx.work_order, :report_spend, spend(grandchild, 7, details))

      work_order = act!(work_order, :report_spend, spend(ctx.child, 5))

      assert %{own_spend_nano: 7, spent_nano: 7} = budget_item(work_order, grandchild)
      assert %{own_spend_nano: 5, spent_nano: 12} = budget_item(work_order, ctx.child)
      assert %{own_spend_nano: 0, spent_nano: 12} = budget_item(work_order, ctx.root)
    end

    test "records nothing for no spend", ctx do
      assert {:ok, [], _} = act(ctx.work_order, :report_spend, spend(ctx.child, 0))
    end

    test "refuses spend that would pass 64 bits on the Work Item or above it", ctx do
      work_order = act!(ctx.work_order, :report_spend, spend(ctx.child, Input.max_bigint()))

      for id <- [ctx.child, ctx.grandchild] do
        assert {:error,
                {:rule, "amount_nano would exceed 64-bit spend for this item or an ancestor"}} =
                 act(work_order, :report_spend, spend(id, 1))
      end
    end

    test "pauses each Work Item in work above it whose spend reaches its budget", ctx do
      work_order =
        ctx.work_order
        |> budget_commit(ctx.root)
        |> budget_commit(ctx.child)
        |> act!(:report_spend, spend(ctx.root, 70))

      {child, root} = {ctx.child, ctx.root}

      assert {:ok,
              [
                %WorkItemSpendReported{},
                %WorkItemPaused{work_item_id: ^root, spent_nano: 100, budget_nano: 100}
              ], work_order} = act(work_order, :report_spend, spend(ctx.grandchild, 30))

      assert %{state: :in_handoff} = budget_item(work_order, ctx.grandchild)
      assert %{state: :in_work} = budget_item(work_order, child)
      assert %{state: :paused} = budget_item(work_order, root)

      assert {:ok, [%WorkItemSpendReported{}, %WorkItemPaused{work_item_id: ^child}], _} =
               act(work_order, :report_spend, spend(child, 10))
    end
  end

  describe "change_budget/2" do
    setup :budget_tree

    test "changes the budget", ctx do
      {child, wo_id, user_id} = {ctx.child, ctx.work_order.id, Ecto.UUID.generate()}

      assert {:ok,
              [
                %WorkItemBudgetChanged{
                  work_item_id: ^child,
                  work_order_id: ^wo_id,
                  delta_nano: -15,
                  old_nano: 40,
                  new_nano: 25,
                  changed_by_user_id: ^user_id
                }
              ], work_order} = act(ctx.work_order, :change_budget, budget(child, -15, user_id))

      assert %{budget_nano: 25} = budget_item(work_order, child)
    end

    test "fits an increase in the parent's unallocated budget, less its spend", ctx do
      work_order =
        ctx.work_order
        |> act!(:report_spend, spend(ctx.root, 30))
        |> act!(:report_spend, spend(ctx.child, 10))

      assert {:ok, [%WorkItemBudgetChanged{new_nano: 70}], _} =
               act(work_order, :change_budget, budget(ctx.child, 30))

      assert {:error, {:rule, message}} = act(work_order, :change_budget, budget(ctx.child, 31))

      assert message =~
               ~r/^amount of .* is more than your unallocated budget of .* \(budget .*, spent .*, held by your open items .*\)$/
    end

    test "checks no unallocated budget for a decrease or on a root Work Item", ctx do
      assert {:ok, [%WorkItemBudgetChanged{new_nano: 1_100}], _} =
               act(ctx.work_order, :change_budget, budget(ctx.root, 1_000))

      assert {:ok, [%WorkItemBudgetChanged{new_nano: 1}], _} =
               act(ctx.work_order, :change_budget, budget(ctx.child, -39))
    end

    test "refuses a budget that is not positive or passes 64 bits", ctx do
      for delta <- [-40, -41] do
        assert {:error, {:rule, "delta_nano must change the budget to a positive 64-bit value"}} =
                 act(ctx.work_order, :change_budget, budget(ctx.child, delta))
      end

      assert {:error, {:rule, "delta_nano must change" <> _}} =
               act(ctx.work_order, :change_budget, budget(ctx.root, Input.max_bigint()))
    end

    test "resumes only the Work Item whose budget changed", ctx do
      work_order =
        ctx.work_order
        |> budget_commit(ctx.root)
        |> budget_commit(ctx.child)
        |> act!(:report_spend, spend(ctx.child, 40))
        |> act!(:report_spend, spend(ctx.root, 60))

      assert %{state: :paused} = budget_item(work_order, ctx.root)
      assert %{state: :paused} = budget_item(work_order, ctx.child)

      assert {:ok, [%WorkItemBudgetChanged{}, %WorkItemResumed{}], work_order} =
               act(work_order, :change_budget, budget(ctx.root, 50))

      assert %{state: :paused} = budget_item(work_order, ctx.child)
      assert %{state: :in_work} = budget_item(work_order, ctx.root)
    end
  end

  describe "the budget check on commit and reject" do
    setup :budget_tree

    test "pauses a Work Item committed with its spend at its budget", ctx do
      work_order = act!(ctx.work_order, :report_spend, spend(ctx.child, 40))
      child = ctx.child

      assert {:ok, [%WorkItemCommitted{}, %WorkItemPaused{work_item_id: ^child}], work_order} =
               act(work_order, :commit_work_item, %{work_item_id: child, understanding: "I will"})

      assert %{state: :paused} = budget_item(work_order, child)
    end

    test "leaves a Work Item committed under its budget in work", ctx do
      work_order = act!(ctx.work_order, :report_spend, spend(ctx.child, 39))

      assert {:ok, [%WorkItemCommitted{}], _} =
               act(work_order, :commit_work_item, %{work_item_id: ctx.child, understanding: "I"})
    end

    test "pauses a Work Item rejected with its spend at its budget", ctx do
      child = ctx.child

      work_order =
        ctx.work_order
        |> budget_commit(child)
        |> act!(:return_work_item, %{work_item_id: child, result: "Done"})
        |> act!(:report_spend, spend(child, 40))

      assert {:ok, [%WorkItemRejected{}, %WorkItemPaused{work_item_id: ^child}], work_order} =
               act(work_order, :reject_work_item, %{
                 work_item_id: child,
                 reason: "Wrong box",
                 rejected_by_user_id: nil
               })

      assert %{state: :paused, attempt: 2} = budget_item(work_order, child)
    end
  end

  describe "the unallocated budget of a parent" do
    setup :budget_tree

    test "subtracts the parent's spend and holds only the unspent budget of children", ctx do
      work_order =
        ctx.work_order
        |> act!(:report_spend, spend(ctx.root, 20))
        |> act!(:report_spend, spend(ctx.child, 15))

      assert {:ok, [%WorkItemCreated{budget_nano: 40}], _} =
               act(
                 work_order,
                 :create_child_work_item,
                 child_params(ctx.root, Ids.new_work_item_id(), 40)
               )

      assert {:error, {:rule, message}} =
               act(
                 work_order,
                 :create_child_work_item,
                 child_params(ctx.root, Ids.new_work_item_id(), 41)
               )

      assert message =~ "is more than your unallocated budget"
    end

    test "holds nothing for a child that spent more than its budget", ctx do
      work_order = act!(ctx.work_order, :report_spend, spend(ctx.child, 50))

      assert {:ok, [%WorkItemCreated{budget_nano: 50}], _} =
               act(
                 work_order,
                 :create_child_work_item,
                 child_params(ctx.root, Ids.new_work_item_id(), 50)
               )
    end
  end

  describe "a Work Item whose parent is paused" do
    setup :paused_tree

    test "cannot be amended", ctx do
      work_order = ctx.work_order |> paused_push_back(ctx.child) |> pause(ctx.parent)

      assert act(work_order, :amend_work_item, amend(ctx.child)) == paused_refusal(ctx.parent)
    end

    test "cannot be accepted", ctx do
      work_order = ctx.work_order |> paused_return(ctx.child) |> pause(ctx.parent)

      assert act(work_order, :accept_work_item, accept(ctx.child)) == paused_refusal(ctx.parent)
    end

    test "cannot be rejected", ctx do
      work_order = ctx.work_order |> paused_return(ctx.child) |> pause(ctx.parent)

      assert act(work_order, :reject_work_item, reject(ctx.child)) == paused_refusal(ctx.parent)
    end

    test "can be cancelled", ctx do
      work_order = pause(ctx.work_order, ctx.parent)

      assert {:ok, [%WorkItemCancelled{}], _} =
               act(work_order, :cancel_work_item, cancel(ctx.child))
    end

    test "cannot have its budget changed", ctx do
      work_order = pause(ctx.work_order, ctx.parent)

      assert act(work_order, :change_budget, paused_budget(ctx.child, -1)) ==
               paused_refusal(ctx.parent)
    end

    test "cannot have its supplier asked", ctx do
      work_order = pause(ctx.work_order, ctx.parent)

      assert act(work_order, :ask, ask(ctx.child, :supplier)) == paused_refusal(ctx.parent)
    end
  end

  describe "an Ask addressed to a paused Work Item" do
    setup :paused_tree

    test "cannot be answered", ctx do
      from_child = ask(ctx.child, :customer)
      to_child = ask(ctx.child, :supplier)

      work_order =
        ctx.work_order
        |> paused_commit(ctx.child)
        |> act!(:ask, from_child)
        |> act!(:ask, to_child)
        |> pause(ctx.child)
        |> pause(ctx.parent)

      assert act(work_order, :answer_ask, answer(from_child.ask_id)) == paused_refusal(ctx.parent)
      assert act(work_order, :answer_ask, answer(to_child.ask_id)) == paused_refusal(ctx.child)
    end
  end

  describe "a paused Work Item" do
    setup :paused_tree

    setup ctx do
      %{work_order: ctx.work_order |> paused_commit(ctx.child) |> pause(ctx.child)}
    end

    test "can have spend reported on it", ctx do
      assert {:ok, [%WorkItemSpendReported{}], _} =
               act(ctx.work_order, :report_spend, paused_spend(ctx.child, 1))
    end
  end

  describe "ask/2" do
    setup :asks_tree

    test "lets the supplier of a root Work Item ask the member who submitted it", ctx do
      params = ask_params(ctx.root, :customer, %{wait: true})
      {ask_id, root, station, user} = {params.ask_id, ctx.root, ctx.station_id, ctx.submitted_by}
      wo_id = ctx.work_order.id
      text = WorkTexts.text_id(wo_id, "Which door?")

      assert {:ok,
              [
                %AskAsked{
                  ask_id: ^ask_id,
                  work_order_id: ^wo_id,
                  work_item_id: ^root,
                  asking_work_item_id: ^root,
                  asking_station_id: ^station,
                  asked_to_kind: :user,
                  asked_to_id: ^user,
                  asked_to_work_item_id: nil,
                  text_id: ^text,
                  wait: true,
                  regarding_id: nil
                }
              ], work_order} = act(ctx.work_order, :ask, params)

      assert %Ask{id: ^ask_id, work_item_id: ^root, state: :open, wait: true} =
               work_order.asks[ask_id]

      assert work_order.work_items[root].ask_ids == [ask_id]
    end

    test "lets the supplier of a child ask the runner of its parent", ctx do
      {child, root, station, child_station} =
        {ctx.child, ctx.root, ctx.station_id, ctx.child_station}

      assert {:ok,
              [
                %AskAsked{
                  work_item_id: ^child,
                  asking_work_item_id: ^child,
                  asking_station_id: ^child_station,
                  asked_to_kind: :station,
                  asked_to_id: ^station,
                  asked_to_work_item_id: ^root
                }
              ], _work_order} = act(ctx.work_order, :ask, ask_params(child, :customer))
    end

    test "lets the runner of a parent ask the supplier of its child", ctx do
      {child, root, station, child_station} =
        {ctx.child, ctx.root, ctx.station_id, ctx.child_station}

      assert {:ok,
              [
                %AskAsked{
                  work_item_id: ^child,
                  asking_work_item_id: ^root,
                  asking_station_id: ^station,
                  asked_to_kind: :station,
                  asked_to_id: ^child_station,
                  asked_to_work_item_id: ^child
                }
              ], _work_order} = act(ctx.work_order, :ask, ask_params(child, :supplier))
    end
  end

  describe "ask/2 regarding an Ask" do
    setup :asks_tree

    setup ctx do
      {work_order, incoming} = add_ask(ctx.work_order, ctx.child, :supplier)
      %{work_order: work_order, incoming: incoming}
    end

    test "asks the customer about an open Ask addressed to the asker", ctx do
      incoming = ctx.incoming

      assert {:ok, [%AskAsked{regarding_id: ^incoming, asked_to_kind: :station}], _} =
               act(
                 ctx.work_order,
                 :ask,
                 ask_params(ctx.child, :customer, %{regarding_id: incoming})
               )
    end

    test "refuses an Ask that is not open, not addressed to the asker or unknown", ctx do
      answered = act!(ctx.work_order, :answer_ask, answer_params(ctx.incoming))
      {work_order, own} = add_ask(ctx.work_order, ctx.child, :customer)

      for {work_order, work_item_id, regarding_id} <- [
            {answered, ctx.child, ctx.incoming},
            {work_order, ctx.child, own},
            {ctx.work_order, ctx.root, ctx.incoming},
            {ctx.work_order, ctx.child, Ids.new_ask_id()}
          ] do
        params = ask_params(work_item_id, :customer, %{regarding_id: regarding_id})
        assert {:error, {:rule, message}} = act(work_order, :ask, params)

        assert message ==
                 "regarding_id must refer to an open Ask addressed to you when asking your customer"
      end
    end

    test "refuses regarding an Ask when asking the supplier", ctx do
      params = ask_params(ctx.child, :supplier, %{regarding_id: ctx.incoming})
      assert {:error, {:rule, "regarding_id must refer" <> _}} = act(ctx.work_order, :ask, params)
    end
  end

  describe "answer_ask/2" do
    setup :asks_tree

    test "answers an open Ask", ctx do
      {work_order, ask_id} = add_ask(ctx.work_order, ctx.root, :customer)
      user_id = Ecto.UUID.generate()
      {root, wo_id} = {ctx.root, work_order.id}
      answer = WorkTexts.text_id(wo_id, "The back door")

      assert {:ok,
              [
                %AskAnswered{
                  ask_id: ^ask_id,
                  work_order_id: ^wo_id,
                  work_item_id: ^root,
                  answer_text_id: ^answer,
                  answered_by_user_id: ^user_id
                }
              ], work_order} = act(work_order, :answer_ask, answer_params(ask_id, user_id))

      assert %Ask{state: :answered, answered_by_user_id: ^user_id} =
               work_order.asks[ask_id]
    end

    test "is not found for an Ask outside the Work Order", ctx do
      assert {:error, {:not_found, _}} =
               act(ctx.work_order, :answer_ask, answer_params(Ids.new_ask_id()))
    end
  end

  describe "closing Asks" do
    setup :asks_tree

    test "accepting a Work Item closes its open Asks in the same action", ctx do
      {work_order, first} = add_ask(ctx.work_order, ctx.child, :customer)
      {work_order, answered} = add_ask(work_order, ctx.child, :supplier)
      {work_order, second} = add_ask(work_order, ctx.child, :supplier)
      {work_order, on_root} = add_ask(work_order, ctx.root, :customer)
      work_order = act!(work_order, :answer_ask, answer_params(answered))
      work_order = put_state(work_order, ctx.child, :in_review)
      child = ctx.child

      assert {:ok,
              [
                %WorkItemAccepted{work_item_id: ^child},
                %AskClosed{ask_id: ^first, work_item_id: ^child, reason: :accepted},
                %AskClosed{ask_id: ^second, work_item_id: ^child, reason: :accepted}
              ], work_order} =
               act(work_order, :accept_work_item, %{work_item_id: child, accepted_by_user_id: nil})

      assert %{state: :closed, close_reason: :accepted} = work_order.asks[first]
      assert %{state: :answered} = work_order.asks[answered]
      assert %{state: :open} = work_order.asks[on_root]
    end

    test "accepting closes the open Asks of the Work Items it ends below", ctx do
      {work_order, on_child} = add_ask(ctx.work_order, ctx.child, :customer)
      work_order = put_state(work_order, ctx.root, :in_review)
      {root, child} = {ctx.root, ctx.child}

      assert {:ok,
              [
                %WorkItemAccepted{work_item_id: ^root},
                %WorkItemCancelled{work_item_id: ^child},
                %AskClosed{ask_id: ^on_child, work_item_id: ^child, reason: :cancelled}
              ], _} =
               act(work_order, :accept_work_item, %{work_item_id: root, accepted_by_user_id: nil})
    end

    test "cancelling closes the open Asks of every Work Item it cancels", ctx do
      {work_order, on_root} = add_ask(ctx.work_order, ctx.root, :customer)
      {work_order, on_child} = add_ask(work_order, ctx.child, :customer)
      {root, child} = {ctx.root, ctx.child}

      assert {:ok,
              [
                %WorkItemCancelled{work_item_id: ^root},
                %AskClosed{ask_id: ^on_root, work_item_id: ^root, reason: :cancelled},
                %WorkItemCancelled{work_item_id: ^child},
                %AskClosed{ask_id: ^on_child, work_item_id: ^child, reason: :cancelled}
              ], work_order} =
               act(work_order, :cancel_work_item, %{
                 work_item_id: root,
                 reason: nil,
                 cancelled_by_user_id: nil
               })

      assert %{state: :closed, close_reason: :cancelled} = work_order.asks[on_child]
    end

    test "leaves a Work Item with no open Asks with its own event only", ctx do
      assert {:ok, [%WorkItemCancelled{}], _} =
               act(ctx.work_order, :cancel_work_item, %{
                 work_item_id: ctx.child,
                 reason: nil,
                 cancelled_by_user_id: nil
               })
    end
  end
end
