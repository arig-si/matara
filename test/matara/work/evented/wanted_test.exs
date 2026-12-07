defmodule Matara.Work.Evented.WantedTest do
  use ExUnit.Case, async: true

  alias Matara.Work.Evented.Wanted
  alias Matara.Work.Events.{RunnerHeld, RunnerRetried, RunnerRunDecided}
  alias Matara.Work.Ids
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

  defp held(story, id, reason, detail),
    do: record(story, %RunnerHeld{work_item_id: id, reason: reason, detail: detail, run: 0})

  defp retried(story, id) do
    record(story, %RunnerRetried{
      work_item_id: id,
      work_order_id: story.work_order.id,
      released: :crashes,
      at: @start
    })
  end

  defp at(index), do: DateTime.add(@start, index, :second)

  defp project(story) do
    story.events
    |> Enum.with_index()
    |> Enum.reduce(%{rows: %{}, asks: []}, fn {event, index}, known ->
      event
      |> Wanted.receive_event(at(index), &lookup(known, &1))
      |> Enum.reduce(known, &write(&2, &1))
    end)
  end

  defp lookup(known, {:work_item, id}), do: known.rows[id] && with_asks(known, known.rows[id])

  defp lookup(known, {:children, id}),
    do: for(row <- Map.values(known.rows), row.parent_id == id, do: with_asks(known, row))

  defp lookup(known, {:ask, id}), do: Enum.find(known.asks, &(&1.id == id))

  defp with_asks(known, row),
    do:
      Map.put(
        row,
        :waited_ask_ids,
        for(ask <- known.asks, ask.work_item_id == row.id, do: ask.id)
      )

  defp write(known, {:wait, ask}), do: %{known | asks: known.asks ++ [ask]}
  defp write(known, {:unwait, id}), do: %{known | asks: Enum.reject(known.asks, &(&1.id == id))}
  defp write(known, {:open, row}), do: put_in(known.rows[row.id], row)
  defp write(known, {:set, id, fields}), do: update_in(known.rows[id], &Map.merge(&1, fields))

  defp wanted(story, id) do
    row = project(story).rows[id]
    {row.value, row.ask_id, row.reason, row.detail}
  end

  test "wants the runner of a Work Item in handoff or in work running", ctx do
    known = project(ctx.story)

    for id <- [ctx.root, ctx.child, ctx.grandchild] do
      assert %{value: "running", ask_id: nil, reason: nil, detail: nil, run: 0} = known.rows[id]
    end
  end

  test "wants it idle for the customer while it is pushed back or in review", ctx do
    story =
      act(ctx.story, :return_work_item, %{work_item_id: ctx.grandchild, result: "Done"})

    assert wanted(story, ctx.grandchild) == {"idle", nil, "customer", nil}

    id = Ids.new_work_item_id()

    story =
      ctx.story
      |> create_child(ctx.grandchild, id, 5)
      |> act(:push_back_work_item, %{work_item_id: id, reasons: "Which box?", handoff_rounds: 3})

    assert wanted(story, id) == {"idle", nil, "customer", nil}
  end

  test "wants it stopped once its Work Item is accepted or cancelled", ctx do
    story =
      ctx.story
      |> act(:return_work_item, %{work_item_id: ctx.grandchild, result: "Done"})
      |> act(:accept_work_item, %{work_item_id: ctx.grandchild, accepted_by_user_id: nil})
      |> held(ctx.grandchild, :crashes, "crashed")

    assert wanted(story, ctx.grandchild) == {"stopped", nil, nil, nil}

    story =
      act(ctx.story, :cancel_work_item, %{
        work_item_id: ctx.child,
        reason: nil,
        cancelled_by_user_id: nil
      })

    assert wanted(story, ctx.child) == {"stopped", nil, nil, nil}
    assert wanted(story, ctx.grandchild) == {"stopped", nil, nil, nil}
    assert wanted(story, ctx.root) == {"running", nil, nil, nil}
  end

  test "wants it idle while it waits on an open Ask, the oldest first", ctx do
    story = ctx.story |> ask(ctx.grandchild, :customer) |> ask(ctx.grandchild, :customer)
    [first, second] = story.work_order.work_items[ctx.grandchild].ask_ids
    assert wanted(story, ctx.grandchild) == {"idle", first, "ask", nil}

    story = answer(story, first)
    assert wanted(story, ctx.grandchild) == {"idle", second, "ask", nil}

    story = answer(story, second)
    assert wanted(story, ctx.grandchild) == {"running", nil, nil, nil}
  end

  test "makes the customer of an Ask to the supplier wait, not the supplier", ctx do
    story = ask(ctx.story, ctx.grandchild, :supplier)
    ask_id = last_ask_id(story, ctx.grandchild)

    assert wanted(story, ctx.child) == {"idle", ask_id, "ask", nil}
    assert wanted(story, ctx.grandchild) == {"running", nil, nil, nil}
  end

  test "does not wait on an Ask that does not wait, nor on one that was closed", ctx do
    story = ask(ctx.story, ctx.grandchild, :customer, false)
    assert wanted(story, ctx.grandchild) == {"running", nil, nil, nil}

    story = ask(ctx.story, ctx.grandchild, :supplier)
    assert {"idle", _ask_id, "ask", nil} = wanted(story, ctx.child)

    story =
      act(story, :cancel_work_item, %{
        work_item_id: ctx.grandchild,
        reason: nil,
        cancelled_by_user_id: nil
      })

    known = project(story)
    assert known.asks == []
    assert {known.rows[ctx.child].value, known.rows[ctx.child].reason} == {"running", nil}
  end

  test "wants it idle while its Runner is held, until a retry releases it", ctx do
    story =
      ctx.story
      |> ask(ctx.grandchild, :customer)
      |> held(ctx.grandchild, :crashes, "crashed 3 times in a row")

    assert wanted(story, ctx.grandchild) ==
             {"idle", nil, "held_crashes", "crashed 3 times in a row"}

    story = retried(story, ctx.grandchild)
    ask_id = last_ask_id(story, ctx.grandchild)
    assert wanted(story, ctx.grandchild) == {"idle", ask_id, "ask", nil}
  end

  test "wants the Work Item and every Work Item below it idle while it is paused", ctx do
    story = pause(ctx.story, ctx.child)

    assert wanted(story, ctx.child) == {"idle", nil, "budget", nil}
    assert wanted(story, ctx.grandchild) == {"idle", nil, "budget", nil}
    assert wanted(story, ctx.root) == {"running", nil, nil, nil}

    story = resume(story, ctx.child)

    assert wanted(story, ctx.child) == {"running", nil, nil, nil}
    assert wanted(story, ctx.grandchild) == {"running", nil, nil, nil}
  end

  test "keeps the work below paused while a Work Item above it is still paused", ctx do
    story =
      ctx.story
      |> pause(ctx.grandchild)
      |> pause(ctx.root)
      |> resume(ctx.grandchild)

    assert wanted(story, ctx.grandchild) == {"idle", nil, "budget", nil}

    story = ctx.story |> pause(ctx.root) |> resume(ctx.root)
    known = project(story)
    assert Enum.map([ctx.child, ctx.grandchild], &known.rows[&1].paused_above) == [false, false]
  end

  test "puts a Hold behind a pause, and the pause behind the customer", ctx do
    story =
      ctx.story
      |> held(ctx.grandchild, :gave_up, "No tools")
      |> pause(ctx.child)

    assert wanted(story, ctx.grandchild) == {"idle", nil, "budget", nil}

    story = resume(story, ctx.child)
    assert wanted(story, ctx.grandchild) == {"idle", nil, "held_gave_up", "No tools"}

    story =
      ctx.story
      |> act(:return_work_item, %{work_item_id: ctx.grandchild, result: "Done"})
      |> pause(ctx.child)

    assert wanted(story, ctx.grandchild) == {"idle", nil, "customer", nil}
  end

  test "moves since when what is wanted or the Hold changes, and only then", ctx do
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

    story = held(story, ctx.grandchild, :crashes, "crashed")
    held = length(story.events) - 1
    assert project(story).rows[ctx.grandchild].since == at(held)

    story = pause(story, ctx.grandchild)
    paused = length(story.events) - 1
    assert project(story).rows[ctx.grandchild].since == at(paused)

    story = retried(story, ctx.grandchild)
    assert project(story).rows[ctx.grandchild].since == at(length(story.events) - 1)
  end

  test "keeps the Run its Runner decided on", ctx do
    story =
      ctx.story
      |> record(%RunnerRunDecided{work_item_id: ctx.grandchild, run: 2, cause: :not_responding})
      |> record(%RunnerRunDecided{work_item_id: ctx.grandchild, run: 1, cause: :retried})

    known = project(story)
    assert known.rows[ctx.grandchild].run == 2
    assert known.rows[ctx.grandchild].since == project(ctx.story).rows[ctx.grandchild].since
  end

  test "changes nothing for events about Work Items and Asks it does not know", ctx do
    story = ctx.story |> ask(ctx.grandchild, :customer, false) |> held(ctx.child, :crashes, "")
    story = answer(story, last_ask_id(story, ctx.grandchild))
    lookup = fn _key -> nil end

    for %type{} = event <- story.events,
        type != Matara.Work.Events.WorkItemCreated,
        do: assert(Wanted.receive_event(event, @start, lookup) == [])
  end
end
