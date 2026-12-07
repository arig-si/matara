defmodule Matara.Work.Evented.InboxFollowerTest do
  use ExUnit.Case, async: true

  alias Matara.EventStore.RecordedEvent
  alias Matara.Work.Evented.InboxFollower
  alias Matara.Work.Ids
  alias Matara.Work.WorkOrder
  alias Matara.Work.WorkOrder.Inbox

  setup do
    root = Ids.new_work_item_id()
    child = Ids.new_work_item_id()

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
      |> act(:commit_work_item, %{work_item_id: root, understanding: "I will"})
      |> act(:create_child_work_item, %{
        work_item_id: root,
        child_work_item_id: child,
        station_id: Ecto.UUID.generate(),
        title: "Packing",
        request: "Pack the delivery",
        acceptance: nil,
        profile: "default",
        budget_nano: 40
      })
      |> act(:push_back_work_item, %{
        work_item_id: child,
        reasons: "Which box?",
        handoff_rounds: 3
      })

    %{story: story, root: root, child: child}
  end

  defp act(story, action, params) do
    {:ok, events} = apply(WorkOrder, action, [story.work_order, params])

    %{
      work_order: Enum.reduce(events, story.work_order, &WorkOrder.apply_event(&2, &1)),
      events: story.events ++ events
    }
  end

  defp follow(story, work_item_id, owner \\ self()) do
    test = self()
    inbox = Enum.reduce(story.events, Inbox.new(work_item_id), &Inbox.apply_event(&2, &1))

    InboxFollower.start_link(
      owner: owner,
      subscribe: fn ->
        send(test, :subscribed)
        {:ok, self()}
      end,
      rebuild: fn ->
        send(test, :rebuilt)
        {inbox, inbox.version}
      end,
      ack: &send(test, {:acked, &1}),
      decode: & &1.data
    )
  end

  defp deliver(follower, story, from_version) do
    events =
      story.events
      |> Enum.with_index(1)
      |> Enum.drop(from_version - 1)
      |> Enum.map(fn {event, version} -> %RecordedEvent{event_number: version, data: event} end)

    send(follower, {:events, events})
    List.last(events).event_number
  end

  test "subscribes before it rebuilds, then tells the inbox as it is", ctx do
    {:ok, _follower} = follow(ctx.story, ctx.root)
    root = ctx.root

    assert_received :subscribed
    assert_received :rebuilt

    assert_receive {:work_item_inbox, ^root,
                    [{"state", %{state: "in_work"}}, {"inbox", %{pending: 1}}]}
  end

  test "skips what the rebuild counted, acknowledges each batch and tells what changed", ctx do
    {:ok, follower} = follow(ctx.story, ctx.root)
    root = ctx.root
    assert_receive {:work_item_inbox, ^root, _snapshot}

    from = length(ctx.story.events)

    story =
      ctx.story
      |> act(:amend_work_item, %{
        work_item_id: ctx.child,
        reply: "The small box",
        title: nil,
        request: nil,
        acceptance: nil,
        amended_by_user_id: nil
      })
      |> act(:report_spend, %{
        work_item_id: ctx.root,
        amount_nano: 5,
        input_tokens: nil,
        output_tokens: nil,
        cache_read_tokens: nil,
        cache_write_tokens: nil,
        model: nil,
        estimate: nil
      })

    last = deliver(follower, story, from)
    assert_receive {:acked, ^last}

    story = act(story, :commit_work_item, %{work_item_id: ctx.child, understanding: "OK"})
    last = deliver(follower, story, last + 1)
    assert_receive {:acked, ^last}

    assert_receive {:work_item_inbox, ^root, frames}
    assert frames == [{"inbox", %{pending: 2}}]
  end

  test "stops after it tells that the Work Item is accepted", ctx do
    {:ok, follower} = follow(ctx.story, ctx.root)
    ref = Process.monitor(follower)
    root = ctx.root
    assert_receive {:work_item_inbox, ^root, _snapshot}

    from = length(ctx.story.events) + 1

    story =
      ctx.story
      |> act(:return_work_item, %{work_item_id: ctx.root, result: "Delivered"})
      |> act(:accept_work_item, %{work_item_id: ctx.root, accepted_by_user_id: nil})

    deliver(follower, story, from)

    assert_receive {:work_item_inbox, ^root,
                    [
                      {"state", %{state: "in_review"}},
                      {"state", %{state: "accepted"}},
                      {"accepted", %{state: "accepted"}}
                    ]}

    assert_receive {:DOWN, ^ref, :process, ^follower, :normal}
  end

  test "tells a final inbox once and does not start", ctx do
    story =
      ctx.story
      |> act(:return_work_item, %{work_item_id: ctx.root, result: "Delivered"})
      |> act(:accept_work_item, %{work_item_id: ctx.root, accepted_by_user_id: nil})

    assert :ignore = follow(story, ctx.root)
    root = ctx.root

    assert_received {:work_item_inbox, ^root,
                     [
                       {"state", %{state: "accepted"}},
                       {"inbox", %{pending: 1}},
                       {"accepted", %{state: "accepted"}}
                     ]}
  end

  test "stops when its owner exits", ctx do
    owner = spawn(fn -> receive(do: (:exit -> :ok)) end)
    {:ok, follower} = follow(ctx.story, ctx.root, owner)
    ref = Process.monitor(follower)

    send(owner, :exit)

    assert_receive {:DOWN, ^ref, :process, ^follower, :normal}
  end

  test "does not start when it cannot subscribe", ctx do
    Process.flag(:trap_exit, true)

    assert {:error, :subscription_already_exists} =
             InboxFollower.start_link(
               owner: self(),
               subscribe: fn -> {:error, :subscription_already_exists} end,
               rebuild: fn -> flunk("rebuilt without a subscription") end,
               ack: fn _version -> :ok end,
               decode: & &1.data
             )

    root = ctx.root
    refute_received {:work_item_inbox, ^root, _frames}
  end
end
