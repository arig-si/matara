defmodule Matara.Work.Projections.Inbox.UpdatesTest do
  use ExUnit.Case, async: true

  alias Matara.Ids
  alias Matara.Work.Events.AskAnswered
  alias Matara.Work.Events.AskAsked
  alias Matara.Work.Events.BlockerRaised
  alias Matara.Work.Events.WorkItemCreated
  alias Matara.Work.InboxMessages
  alias Matara.Work.Projections.Inbox.Updates
  alias Matara.Work.Text
  alias Matara.Work.Views.WorkItemInboxEntry
  alias Matara.Work.WorkOrder
  alias Matara.WorkTexts

  setup do
    root = Ids.new_work_item_id()
    child = Ids.new_work_item_id()
    lead = Ecto.UUID.generate()
    packer = Ecto.UUID.generate()
    member = Ecto.UUID.generate()

    story =
      %{work_order: %WorkOrder{id: Ids.new_work_order_id()}, events: [], texts: %{}}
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
    {params, texts} = WorkTexts.refer_with_texts(params, story.work_order.id)
    {:ok, events} = apply(WorkOrder, action, [story.work_order, params])

    %{
      work_order: Enum.reduce(events, story.work_order, &WorkOrder.apply_event(&2, &1)),
      events: story.events ++ events,
      texts: Map.merge(story.texts, texts)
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
    params = %{
      work_item_id: id,
      reply: "The small box",
      title: nil,
      request: nil,
      acceptance: nil,
      amended_by_user_id: nil
    }

    act(story, :amend_work_item, Map.merge(params, changes))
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
      regarding_id: nil,
      asked_at: DateTime.utc_now()
    })
  end

  defp blocked(story, id, reason, detail) do
    record(story, %BlockerRaised{
      blocker_id: Ids.new_blocker_id(),
      work_item_id: id,
      work_order_id: story.work_order.id,
      reason: reason,
      detail: detail,
      raised_by: "runner:#{id}",
      raised_at: DateTime.utc_now()
    })
  end

  defp record(story, event), do: %{story | events: story.events ++ [event]}

  defp last_ask_id(story, id), do: List.last(story.work_order.work_items[id].ask_ids)

  defp project(story) do
    known = %{work_items: %{}, asks: %{}, entries: %{}, states: %{}}

    story.events
    |> Enum.with_index(1)
    |> Enum.reduce(known, fn {event, position}, known ->
      event
      |> Updates.updates_for(data(known, event))
      |> Enum.reduce(known, &apply_update(&2, position, &1))
    end)
  end

  defp data(known, %AskAsked{asked_to_work_item_id: id}), do: %{item: known.work_items[id]}

  defp data(known, %AskAnswered{ask_id: id}) do
    case known.asks[id] do
      nil -> %{}
      ask -> %{ask: ask, item: known.work_items[ask.asking_work_item_id]}
    end
  end

  defp data(known, %{work_item_id: id}) do
    case known.work_items[id] do
      nil -> %{}
      item -> %{item: item, parent: known.work_items[item.parent_id]}
    end
  end

  defp data(_known, _event), do: %{}

  defp apply_update(known, _position, {:open_inbox, inbox}),
    do: %{put_in(known.work_items[inbox.id], inbox) | states: told(known, inbox.id, inbox.state)}

  defp apply_update(known, _position, {:record_ask, ask}), do: put_in(known.asks[ask.id], ask)

  defp apply_update(known, _position, {:set_state, id, state}) do
    known = put_in(known.work_items[id].state, state)
    %{known | states: told(known, id, state)}
  end

  defp apply_update(known, position, {:add_entry, id, entry}),
    do:
      update_in(
        known.entries,
        &Map.update(&1, id, [{position, entry}], fn e -> e ++ [{position, entry}] end)
      )

  defp told(known, id, state), do: Map.update(known.states, id, [state], &(&1 ++ [state]))

  defp texts(story, id, names) do
    story
    |> project()
    |> Map.fetch!(:entries)
    |> Map.get(id, [])
    |> Enum.map(fn {_position, entry} ->
      InboxMessages.message(with_texts(entry, story.texts), names)
    end)
  end

  defp with_texts(entry, texts) do
    for name <- WorkItemInboxEntry.__schema__(:associations), into: entry do
      id = entry[:"#{name}_id"]
      {name, id && %Text{body: texts[id]}}
    end
  end

  test "receives its children's push back, commit, result and cancellation", ctx do
    story =
      ctx.story
      |> push_back(ctx.child)
      |> amend(ctx.child)
      |> return(ctx.child)
      |> act(:cancel_work_item, %{work_item_id: ctx.child, reason: nil, cancelled_by_user_id: nil})

    c = to_string(ctx.child)

    assert texts(story, ctx.root, ctx.names) == [
             "packer pushed back on Work Item #{c} (round 1 of 3). Its reasons:\nWhich box?\n" <>
               "Reply with amend_work_item(work_item_id: \"#{c}\", reply, title?, request?, acceptance?), changing the item or keeping it as it is.",
             "packer committed to Work Item #{c}. Its understanding:\nI will\nNothing needs acknowledging.",
             "Result returned by packer for Work Item #{c}. Use accept(work_item_id) or reject(work_item_id, reason).\nDone",
             "You cancelled Work Item #{c}. No reason was given.\n" <>
               "It and every item below it that was not accepted are gone: expect no result from them, and do not wait for them."
           ]
  end

  test "names the user who cancelled a child", ctx do
    story =
      act(ctx.story, :cancel_work_item, %{
        work_item_id: ctx.child,
        reason: "Not needed",
        cancelled_by_user_id: ctx.member
      })

    assert texts(story, ctx.root, ctx.names) == [
             "Work Item #{ctx.child} was cancelled by member@example.com. Reason:\nNot needed\n" <>
               "It and every item below it that was not accepted are gone: expect no result from them, and do not wait for them."
           ]
  end

  test "names an actor that no longer exists as deleted", ctx do
    story = push_back(ctx.story, ctx.child)
    assert [text] = texts(story, ctx.root, %{})
    assert text =~ "[a deleted station] pushed back on"

    story =
      act(ctx.story, :change_budget, %{
        work_item_id: ctx.root,
        delta_nano: -10,
        changed_by_user_id: ctx.member
      })

    assert [text] = texts(story, ctx.root, %{})
    assert text =~ "(by [a deleted user])."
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

  test "names the user who changed the budget of a root Work Item", ctx do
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
      |> act(:answer_ask, %{
        ask_id: incoming,
        answer: "Large",
        answered_by_user_id: nil,
        answered_at: DateTime.utc_now()
      })
      |> ask(ctx.root, :customer, "Which door?")

    outgoing = last_ask_id(story, ctx.root)

    story =
      act(story, :answer_ask, %{
        ask_id: outgoing,
        answer: "The back door",
        answered_by_user_id: ctx.member,
        answered_at: DateTime.utc_now()
      })

    assert texts(story, ctx.root, ctx.names) == [
             "Ask #{incoming} from packer about Work Item #{ctx.child} (they are waiting for your answer):\n" <>
               "Which size?\nAnswer it with answer(ask_id: \"#{incoming}\", answer).",
             "Answer to your Ask #{outgoing}, from member@example.com:\nThe back door"
           ]

    assert texts(story, ctx.child, ctx.names) == [
             "Answer to your Ask #{incoming}, from lead:\nLarge"
           ]
  end

  test "keeps what belongs to other Work Items out", ctx do
    story =
      ctx.story
      |> act(:change_budget, %{
        work_item_id: ctx.root,
        delta_nano: 10,
        changed_by_user_id: ctx.member
      })
      |> push_back(ctx.child)

    assert texts(story, ctx.child, ctx.names) == []
    assert [_budget, _push_back] = texts(story, ctx.root, ctx.names)
  end

  test "follows the state of every Work Item and tells each change once", ctx do
    known =
      ctx.story
      |> push_back(ctx.child)
      |> amend(ctx.child)
      |> commit(ctx.child)
      |> spend(ctx.child, 40)
      |> act(:change_budget, %{work_item_id: ctx.child, delta_nano: 10, changed_by_user_id: nil})
      |> project()

    assert known.states[ctx.root] == [:in_handoff, :in_work]

    assert known.states[ctx.child] == [
             :in_handoff,
             :pushed_back,
             :in_handoff,
             :in_work,
             :paused,
             :in_work
           ]

    assert known.work_items[ctx.child].state == :in_work
  end

  test "gives each entry the position of its event", ctx do
    story = push_back(ctx.story, ctx.child)
    known = project(story)

    assert [{position, _entry}] = known.entries[ctx.root]
    assert position == length(story.events)
  end

  test "receives nothing once its Work Item is accepted", ctx do
    story =
      ctx.story
      |> act(:return_work_item, %{work_item_id: ctx.root, result: "Delivered"})
      |> act(:accept_work_item, %{work_item_id: ctx.root, accepted_by_user_id: nil})

    known = project(story)
    assert known.work_items[ctx.root].state == :accepted
    assert texts(story, ctx.root, ctx.names) == []
  end

  test "ignores events about Work Items and Asks it does not know", ctx do
    story = ctx.story |> push_back(ctx.child) |> amend(ctx.child)

    for %type{} = event <- story.events,
        type != WorkItemCreated,
        do: assert(Updates.updates_for(event, %{}) == [])

    story = ask(ctx.story, ctx.child, :customer, "Which size?")
    ask_id = last_ask_id(story, ctx.child)

    story =
      act(story, :answer_ask, %{
        ask_id: ask_id,
        answer: "Large",
        answered_by_user_id: nil,
        answered_at: DateTime.utc_now()
      })

    answered = List.last(story.events)

    assert Updates.updates_for(answered, %{}) == []
  end

  test "receives each Blocker a child raises", ctx do
    story =
      ctx.story
      |> blocked(ctx.child, "crashes", "crashed 3 times in a row")
      |> blocked(ctx.child, "not_responding", "silent")
      |> blocked(ctx.child, "gave_up", "No tools")
      |> blocked(ctx.child, "image_incompatible", "Wrong platform")
      |> blocked(ctx.child, "needs_access", "No key")

    c = to_string(ctx.child)

    choices =
      "retry(work_item_id: \"#{c}\", reason?) clears the Blocker and starts it again as it is; " <>
        "amend_work_item(work_item_id: \"#{c}\", reply, title?, request?, acceptance?) changes it first and sends it back to handoff; " <>
        "cancel(work_item_id: \"#{c}\", reason?) drops it. (reject is only for a result it returned.)"

    raised = ", and it raised a Blocker that stays open until it is cleared. Why:\n"

    assert texts(story, ctx.root, ctx.names) == [
             "The Worker of Work Item #{c} is blocked (crashes)" <>
               raised <> "crashed 3 times in a row\n" <> choices,
             "The Worker of Work Item #{c} is blocked (not_responding)" <>
               raised <> "silent\n" <> choices,
             "The Worker of Work Item #{c} is blocked (gave_up)" <>
               raised <> "No tools\n" <> choices,
             "The Worker of Work Item #{c} is blocked (image_incompatible)" <>
               raised <> "Wrong platform\n" <> choices,
             "The Worker of Work Item #{c} is blocked (needs_access)" <>
               raised <> "No key\n" <> choices
           ]

    assert texts(story, ctx.child, ctx.names) == []
  end

  test "receives no Blocker of its own Work Item, nor once it is accepted", ctx do
    story = blocked(ctx.story, ctx.root, "crashes", "crashed 3 times in a row")
    assert texts(story, ctx.root, ctx.names) == []

    story =
      ctx.story
      |> act(:return_work_item, %{work_item_id: ctx.root, result: "Delivered"})
      |> act(:accept_work_item, %{work_item_id: ctx.root, accepted_by_user_id: nil})
      |> blocked(ctx.child, "crashes", "crashed 3 times in a row")

    assert texts(story, ctx.root, ctx.names) == []
  end
end
