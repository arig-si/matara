defmodule Matara.Work.WantedTest do
  use ExUnit.Case, async: true

  alias Matara.Work.Events.BlockerRaised
  alias Matara.Work.Ids
  alias Matara.Work.Wanted
  alias Matara.Work.WorkOrder
  alias Matara.WorkTexts

  @start ~U[2026-12-07 10:00:00.000000Z]

  setup do
    root = Ids.new_work_item_id()
    child = Ids.new_work_item_id()
    grandchild = Ids.new_work_item_id()

    story =
      %{work_order: %WorkOrder{id: Ids.new_work_order_id()}, events: []}
      |> act(:submit_work_order, %{
        floor_id: Ecto.UUID.generate(),
        revision_id: Ecto.UUID.generate(),
        station_id: Ecto.UUID.generate(),
        customer_id: nil,
        due_on: nil,
        title: "Delivery",
        request: "Prepare the delivery",
        acceptance: "Delivered",
        profile: "default",
        budget_nano: 100,
        root_work_item_id: root,
        submitted_by_user_id: Ecto.UUID.generate()
      })
      |> commit(root)
      |> create_child(root, child, 40)
      |> commit(child)
      |> create_child(child, grandchild, 10)
      |> commit(grandchild)

    %{story: story, root: root, child: child, grandchild: grandchild}
  end

  defp act(story, action, params) do
    {:ok, events} =
      apply(WorkOrder, action, [story.work_order, WorkTexts.refer(params, story.work_order.id)])

    %{
      work_order: Enum.reduce(events, story.work_order, &WorkOrder.apply_event(&2, &1)),
      events: story.events ++ events
    }
  end

  defp record(story, event), do: %{story | events: story.events ++ [event]}

  defp commit(story, id),
    do: act(story, :commit_work_item, %{work_item_id: id, understanding: "I will"})

  defp create_child(story, parent, child, budget) do
    act(story, :create_child_work_item, %{
      work_item_id: parent,
      child_work_item_id: child,
      station_id: Ecto.UUID.generate(),
      title: "Part",
      request: "Do a part",
      acceptance: nil,
      profile: "default",
      budget_nano: budget
    })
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

  defp pause(story, id), do: spend(story, id, story.work_order.work_items[id].budget_nano)

  defp resume(story, id),
    do: act(story, :change_budget, %{work_item_id: id, delta_nano: 10, changed_by_user_id: nil})

  defp ask(story, id, ask_to, wait \\ true) do
    act(story, :ask, %{
      work_item_id: id,
      ask_id: Ids.new_ask_id(),
      ask_to: ask_to,
      text: "Which box?",
      wait: wait,
      regarding_id: nil
    })
  end

  defp answer(story, ask_id),
    do:
      act(story, :answer_ask, %{ask_id: ask_id, answer: "The small one", answered_by_user_id: nil})

  defp last_ask_id(story, id), do: List.last(story.work_order.work_items[id].ask_ids)

  defp blocked(story, id, reason) do
    record(story, %BlockerRaised{
      blocker_id: Ids.new_blocker_id(),
      work_item_id: id,
      work_order_id: story.work_order.id,
      reason: reason,
      raised_by: "runner:#{id}/1"
    })
  end

  defp at(index), do: DateTime.shift(@start, second: index)

  defp project(story) do
    rows =
      story.events
      |> Enum.with_index()
      |> Enum.reduce(%{}, fn {event, index}, rows ->
        Wanted.receive_event(event, at(index), rows)
      end)

    %{rows: rows}
  end

  defp wanted(story, id) do
    row = project(story).rows[id]
    {row.value, row.ask_id, row.reason}
  end

  test "wants the runner of a Work Item in handoff or in work running", ctx do
    known = project(ctx.story)

    for id <- [ctx.root, ctx.child, ctx.grandchild] do
      assert %{value: "running", ask_id: nil, reason: nil} = known.rows[id]
    end
  end

  test "wants it idle for the customer while it is pushed back or in review", ctx do
    story =
      act(ctx.story, :return_work_item, %{work_item_id: ctx.grandchild, result: "Done"})

    assert wanted(story, ctx.grandchild) == {"idle", nil, "customer"}

    id = Ids.new_work_item_id()

    story =
      ctx.story
      |> create_child(ctx.grandchild, id, 5)
      |> act(:push_back_work_item, %{work_item_id: id, reasons: "Which box?", handoff_rounds: 3})

    assert wanted(story, id) == {"idle", nil, "customer"}
  end

  test "wants it stopped once its Work Item is accepted or cancelled", ctx do
    story =
      ctx.story
      |> act(:return_work_item, %{work_item_id: ctx.grandchild, result: "Done"})
      |> act(:accept_work_item, %{work_item_id: ctx.grandchild, accepted_by_user_id: nil})

    assert wanted(story, ctx.grandchild) == {"stopped", nil, nil}

    story =
      act(ctx.story, :cancel_work_item, %{
        work_item_id: ctx.child,
        reason: nil,
        cancelled_by_user_id: nil
      })

    assert wanted(story, ctx.child) == {"stopped", nil, nil}
    assert wanted(story, ctx.grandchild) == {"stopped", nil, nil}
    assert wanted(story, ctx.root) == {"running", nil, nil}
  end

  test "wants it idle while it waits on an open Ask, the oldest first", ctx do
    story = ctx.story |> ask(ctx.grandchild, :customer) |> ask(ctx.grandchild, :customer)
    [first, second] = story.work_order.work_items[ctx.grandchild].ask_ids
    assert wanted(story, ctx.grandchild) == {"idle", first, "ask"}

    story = answer(story, first)
    assert wanted(story, ctx.grandchild) == {"idle", second, "ask"}

    story = answer(story, second)
    assert wanted(story, ctx.grandchild) == {"running", nil, nil}
  end

  test "makes the customer of an Ask to the supplier wait, not the supplier", ctx do
    story = ask(ctx.story, ctx.grandchild, :supplier)
    ask_id = last_ask_id(story, ctx.grandchild)

    assert wanted(story, ctx.child) == {"idle", ask_id, "ask"}
    assert wanted(story, ctx.grandchild) == {"running", nil, nil}
  end

  test "wants it running to answer an Ask while its customer reviews it", ctx do
    story =
      ctx.story
      |> act(:return_work_item, %{work_item_id: ctx.grandchild, result: "Done"})
      |> ask(ctx.grandchild, :supplier, false)

    assert wanted(story, ctx.grandchild) == {"running", nil, nil}

    story = answer(story, last_ask_id(story, ctx.grandchild))
    assert wanted(story, ctx.grandchild) == {"idle", nil, "customer"}
  end

  test "keeps it idle for the budget even with an Ask to answer", ctx do
    story = ctx.story |> ask(ctx.grandchild, :supplier, false) |> pause(ctx.grandchild)
    assert wanted(story, ctx.grandchild) == {"idle", nil, "budget"}
  end

  test "does not wait on an Ask that does not wait, nor on one that was closed", ctx do
    story = ask(ctx.story, ctx.grandchild, :customer, false)
    assert wanted(story, ctx.grandchild) == {"running", nil, nil}

    story = ask(ctx.story, ctx.grandchild, :supplier)
    assert {"idle", _ask_id, "ask"} = wanted(story, ctx.child)

    story =
      act(story, :cancel_work_item, %{
        work_item_id: ctx.grandchild,
        reason: nil,
        cancelled_by_user_id: nil
      })

    known = project(story)
    assert known.rows[ctx.child].waited_ask_ids == []
    assert {known.rows[ctx.child].value, known.rows[ctx.child].reason} == {"running", nil}
  end

  test "keeps wanting it running while it has an open Blocker", ctx do
    story = blocked(ctx.story, ctx.grandchild, "crashes")
    assert wanted(story, ctx.grandchild) == {"running", nil, nil}
  end

  test "wants the Work Item and every Work Item below it idle while it is paused", ctx do
    story = pause(ctx.story, ctx.child)

    assert wanted(story, ctx.child) == {"idle", nil, "budget"}
    assert wanted(story, ctx.grandchild) == {"idle", nil, "budget"}
    assert wanted(story, ctx.root) == {"running", nil, nil}

    story = resume(story, ctx.child)

    assert wanted(story, ctx.child) == {"running", nil, nil}
    assert wanted(story, ctx.grandchild) == {"running", nil, nil}
  end

  test "keeps the work below paused while a Work Item above it is still paused", ctx do
    story =
      ctx.story
      |> pause(ctx.grandchild)
      |> pause(ctx.root)
      |> resume(ctx.grandchild)

    assert wanted(story, ctx.grandchild) == {"idle", nil, "budget"}

    story = ctx.story |> pause(ctx.root) |> resume(ctx.root)
    known = project(story)
    assert Enum.map([ctx.child, ctx.grandchild], &known.rows[&1].paused_above) == [false, false]
  end

  test "puts the pause behind the customer", ctx do
    story =
      ctx.story
      |> act(:return_work_item, %{work_item_id: ctx.grandchild, result: "Done"})
      |> pause(ctx.child)

    assert wanted(story, ctx.grandchild) == {"idle", nil, "customer"}
  end

  test "moves since when what is wanted changes, and only then", ctx do
    story = ask(ctx.story, ctx.grandchild, :customer)
    asked = length(story.events) - 1

    story =
      story
      |> spend(ctx.grandchild, 1)
      |> act(:change_budget, %{
        work_item_id: ctx.grandchild,
        delta_nano: 5,
        changed_by_user_id: nil
      })

    assert project(story).rows[ctx.grandchild].since == at(asked)

    story = blocked(story, ctx.grandchild, "crashes")
    assert project(story).rows[ctx.grandchild].since == at(asked)

    story = pause(story, ctx.grandchild)
    paused = length(story.events) - 1
    assert project(story).rows[ctx.grandchild].since == at(paused)
  end

  test "changes nothing for events about Work Items it does not know", ctx do
    story = ctx.story |> ask(ctx.grandchild, :customer, false) |> blocked(ctx.child, "crashes")
    story = answer(story, last_ask_id(story, ctx.grandchild))

    for %type{} = event <- story.events,
        type != Matara.Work.Events.WorkItemCreated,
        do: assert(Wanted.receive_event(event, @start, %{}) == %{})
  end
end
