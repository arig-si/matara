defmodule Matara.Work.WorkOrder.InboxTest do
  use ExUnit.Case, async: true

  alias Matara.Work.Events.WorkItemCursorMoved
  alias Matara.Work.Ids
  alias Matara.Work.WorkOrder
  alias Matara.Work.WorkOrder.{Inbox, InboxWording}

  setup do
    root = Ids.new_work_item_id()
    child = Ids.new_work_item_id()
    lead = Ecto.UUID.generate()
    packer = Ecto.UUID.generate()
    member = Ecto.UUID.generate()
    work_order_id = Ids.new_work_order_id()

    story =
      %{work_order: %WorkOrder{id: work_order_id}, events: []}
      |> act(:submit_work_order, %{
        floor_id: Ecto.UUID.generate(),
        revision_id: Ecto.UUID.generate(),
        station_id: lead,
        customer_id: nil,
        due_on: nil,
        title: "Delivery",
        request: "Prepare the delivery",
        acceptance: "Delivered",
        profile: "default",
        budget_nano: 100,
        root_work_item_id: root,
        submitted_by_user_id: member
      })
      |> commit(root)
      |> act(:create_child_work_item, %{
        work_item_id: root,
        child_work_item_id: child,
        station_id: packer,
        title: "Packing",
        request: "Pack the delivery",
        acceptance: nil,
        profile: "default",
        budget_nano: 40
      })

    names = %{
      {:station, lead} => "lead",
      {:station, packer} => "packer",
      {:user, member} => "member@example.com"
    }

    %{story: story, root: root, child: child, member: member, names: names}
  end

  defp act(story, action, params) do
    {:ok, events} = apply(WorkOrder, action, [story.work_order, params])

    %{
      work_order: Enum.reduce(events, story.work_order, &WorkOrder.apply_event(&2, &1)),
      events: story.events ++ events
    }
  end

  defp commit(story, id),
    do: act(story, :commit_work_item, %{work_item_id: id, understanding: "I will"})

  defp push_back(story, id),
    do:
      act(story, :push_back_work_item, %{
        work_item_id: id,
        reasons: "Which box?",
        handoff_rounds: 3
      })

  defp return(story, id),
    do: story |> commit(id) |> act(:return_work_item, %{work_item_id: id, result: "Done"})

  defp amend(story, id, changes \\ %{}) do
    act(
      story,
      :amend_work_item,
      Map.merge(
        %{
          work_item_id: id,
          reply: "The small box",
          title: nil,
          request: nil,
          acceptance: nil,
          amended_by_user_id: nil
        },
        changes
      )
    )
  end

  defp spend(story, id, amount) do
    act(story, :report_spend, %{
      work_item_id: id,
      amount_nano: amount,
      input_tokens: nil,
      output_tokens: nil,
      cache_read_tokens: nil,
      cache_write_tokens: nil,
      model: nil,
      estimate: nil
    })
  end

  defp ask(story, id, ask_to, text) do
    act(story, :ask, %{
      work_item_id: id,
      ask_id: Ids.new_ask_id(),
      ask_to: ask_to,
      text: text,
      wait: true,
      regarding_id: nil
    })
  end

  defp last_ask_id(story, id), do: List.last(story.work_order.work_items[id].ask_ids)

  defp inbox(story, id), do: fold(story.events, Inbox.new(id))

  defp fold(events, inbox), do: Enum.reduce(events, inbox, &Inbox.apply_event(&2, &1))

  defp read(inbox, names, limit \\ 100) do
    {entries, pending, events} = Inbox.read(inbox, limit)
    {InboxWording.read(entries, pending, Inbox.state(inbox) == :paused, names), events}
  end

  defp texts(story, id, names) do
    {%{entries: entries}, _events} = story |> inbox(id) |> read(names)
    Enum.map(entries, & &1.text)
  end

  test "counts every event of the Work Order as a version", ctx do
    inbox = inbox(ctx.story, ctx.root)

    assert inbox.version == length(ctx.story.events)
    assert inbox.pending == 0
    assert Inbox.state(inbox) == :in_work
  end

  test "receives its children's push back, commit, result and cancellation", ctx do
    story =
      ctx.story
      |> push_back(ctx.child)
      |> amend(ctx.child)
      |> return(ctx.child)
      |> act(:cancel_work_item, %{
        work_item_id: ctx.child,
        reason: nil,
        cancelled_by_user_id: nil
      })

    c = to_string(ctx.child)

    assert texts(story, ctx.root, ctx.names) == [
             "packer pushed back on Work Item #{c} (round 1 of 3). Its reasons:\nWhich box?\n" <>
               "Reply with amend_work_item(item_id: \"#{c}\", reply, title?, request?, acceptance?), changing the item or keeping it as it is.",
             "packer committed to Work Item #{c}. Its understanding:\nI will\nNothing needs acknowledging.",
             "Result returned by packer for Work Item #{c}. Use accept(item_id) or reject(item_id, reason).\nDone",
             "You cancelled Work Item #{c}. No reason was given.\n" <>
               "It and every item below it that was not accepted are gone: expect no result from them, and do not wait for them."
           ]
  end

  test "receives the amendment, rejection and budget change of its own Work Item", ctx do
    story =
      ctx.story
      |> push_back(ctx.child)
      |> amend(ctx.child, %{title: "Small packing"})
      |> return(ctx.child)
      |> act(:reject_work_item, %{
        work_item_id: ctx.child,
        reason: "Wrong box",
        rejected_by_user_id: nil
      })
      |> act(:change_budget, %{work_item_id: ctx.child, delta_nano: 10, changed_by_user_id: nil})

    assert texts(story, ctx.child, ctx.names) == [
             "Your item was amended by lead, a reply to your push back:\nThe small box\n" <>
               "New title:\nSmall packing\nReview it again, then commit_work_item or push_back.",
             "Your result was rejected by lead. Reason:\nWrong box",
             "Your budget changed from <$0.01 to <$0.01 (by lead)."
           ]
  end

  test "names the person who changed the budget of a root Work Item", ctx do
    story =
      act(ctx.story, :change_budget, %{
        work_item_id: ctx.root,
        delta_nano: -10,
        changed_by_user_id: ctx.member
      })

    assert [text] = texts(story, ctx.root, ctx.names)
    assert text =~ "(by member@example.com)."
  end

  test "says an amendment after a commit starts the handoff again", ctx do
    story = ctx.story |> commit(ctx.child) |> amend(ctx.child)

    assert texts(story, ctx.child, ctx.names) == [
             "Your item was amended by lead, amended after you committed: it is back in handoff with fresh rounds of push back:\n" <>
               "The small box\nThe item is unchanged.\nReview it again, then commit_work_item or push_back."
           ]
  end

  test "receives the Asks to it and the answers to its own Asks", ctx do
    story = ask(ctx.story, ctx.child, :customer, "Which size?")
    incoming = last_ask_id(story, ctx.child)

    story =
      story
      |> act(:answer_ask, %{ask_id: incoming, answer: "Large", answered_by_user_id: nil})
      |> ask(ctx.root, :customer, "Which door?")

    assert texts(story, ctx.root, ctx.names) == [
             "Ask #{incoming} from packer about Work Item #{ctx.child} (they are waiting for your answer):\n" <>
               "Which size?\nAnswer it with answer(ask_id: \"#{incoming}\", answer)."
           ]

    assert texts(story, ctx.child, ctx.names) == [
             "Answer to your Ask #{incoming}, from lead:\nLarge"
           ]
  end

  test "leaves out what belongs to other Work Items", ctx do
    story =
      ctx.story
      |> act(:change_budget, %{
        work_item_id: ctx.root,
        delta_nano: 10,
        changed_by_user_id: ctx.member
      })
      |> push_back(ctx.child)

    child = inbox(story, ctx.child)
    {_read, [move]} = story |> inbox(ctx.root) |> read(ctx.names)

    assert child.pending == 0
    assert fold([move], child).cursor == 0
  end

  test "reads up to the limit and moves the cursor past what it read", ctx do
    story = ctx.story |> push_back(ctx.child) |> amend(ctx.child) |> commit(ctx.child)
    inbox = inbox(story, ctx.root)

    assert {%{entries: [first], pending: 1, text: "1 new, oldest first:\n\n1. " <> _}, [move]} =
             read(inbox, ctx.names, 1)

    assert %WorkItemCursorMoved{work_item_id: root, from: 0, to: to} = move
    assert root == ctx.root
    assert to == first.version

    inbox = fold([move], inbox)
    assert inbox.cursor == to
    assert inbox.pending == 1

    assert {%{entries: [second], pending: 0}, [%WorkItemCursorMoved{from: ^to}]} =
             read(inbox, ctx.names)

    assert second.text =~ "committed to Work Item"
  end

  test "finds nothing new and keeps its cursor when it is empty", ctx do
    assert {%{entries: [], pending: 0, text: "Nothing new."}, []} =
             ctx.story |> inbox(ctx.root) |> read(ctx.names)
  end

  test "keeps its cursor while its Work Item is paused", ctx do
    story =
      ctx.story
      |> commit(ctx.child)
      |> ask(ctx.child, :supplier, "How far along?")
      |> spend(ctx.child, 40)

    inbox = inbox(story, ctx.child)
    assert Inbox.state(inbox) == :paused

    assert {%{entries: [_ask], pending: 1, text: text}, []} = read(inbox, ctx.names)

    assert text =~
             ~r/^1 new, oldest first:.*\nThe inbox cursor stays in place while your Work Item is paused for budget\.$/s
  end

  test "receives nothing once its Work Item is accepted", ctx do
    story =
      ctx.story
      |> act(:return_work_item, %{work_item_id: ctx.root, result: "Delivered"})
      |> act(:accept_work_item, %{work_item_id: ctx.root, accepted_by_user_id: nil})
      |> commit(ctx.child)

    inbox = inbox(story, ctx.root)

    assert Inbox.final?(inbox)
    assert inbox.pending == 0
  end

  test "describes a new inbox and its changes as wake frames", ctx do
    before = inbox(ctx.story, ctx.root)

    assert Inbox.frames(nil, before) == [{"state", %{state: "in_work"}}]

    story = push_back(ctx.story, ctx.child)
    pushed_back = inbox(story, ctx.root)
    assert Inbox.frames(before, pushed_back) == [{"inbox", %{pending: 1}}]

    story = story |> amend(ctx.child) |> return(ctx.child)
    returned = inbox(story, ctx.root)
    assert Inbox.frames(pushed_back, returned) == [{"inbox", %{pending: 3}}]

    story = act(story, :return_work_item, %{work_item_id: ctx.root, result: "Delivered"})
    in_review = inbox(story, ctx.root)
    assert Inbox.frames(returned, in_review) == [{"state", %{state: "in_review"}}]

    story = act(story, :accept_work_item, %{work_item_id: ctx.root, accepted_by_user_id: nil})
    accepted = inbox(story, ctx.root)

    assert Inbox.frames(in_review, accepted) == [
             {"state", %{state: "accepted"}},
             {"accepted", %{state: "accepted"}}
           ]

    assert Inbox.frames(accepted, accepted) == []
  end
end
