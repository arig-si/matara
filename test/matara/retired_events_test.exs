defmodule Matara.RetiredEventsTest do
  use Matara.DataCase, async: true

  alias EventSourcing.EventData
  alias EventSourcing.Streams
  alias Matara.AcceptanceFixtures
  alias Matara.Accounts
  alias Matara.CrossContext
  alias Matara.EventStore
  alias Matara.Revisions
  alias Matara.Runtime.RunStream
  alias Matara.Work.Partition
  alias Matara.Work.Projections

  setup do
    owner = Accounts.scope_for_user(AcceptanceFixtures.user(:owner))
    {:ok, floor} = CrossContext.create_floor(owner, %{"name" => "Retired"})
    {:ok, %{data: [group]}} = Revisions.list_groups(owner, floor.default_revision_id, %{})

    {:ok, _} =
      Matara.ByID.create_station(owner, floor.default_revision_id, %{
        "group_id" => group.id,
        "name" => "lead"
      })

    {:ok, work_order, _version} =
      submit_work_order(owner, %{
        "floor_id" => floor.id,
        "title" => "Delivery",
        "request" => "Prepare the delivery",
        "budget_nano" => 100
      })

    %{
      work_order_id: to_string(work_order.id),
      root: to_string(work_order.root_work_item_id)
    }
  end

  defp store_retired(stream, type) do
    {:ok, events} = EventStore.read(stream)

    event = %EventData{event_type: type, data: %{}}
    multi = Streams.append(stream, length(events), [event], partition_id: Partition.id())
    {:ok, _} = Repo.transaction(multi)

    length(events) + 1
  end

  test "projections skip a stored retired event", ctx do
    version = store_retired(ctx.work_order_id, "work_item.profile_changed")

    for projection <- [
          Projections.Attachments.projection(),
          Projections.Blockers.projection(),
          Projections.History.projection(),
          Projections.Inbox.projection()
        ] do
      projection = %{projection | name: "#{projection.name}_retired"}

      start_supervised!(
        EventStore.subscriber_spec(EventStore.in_sandbox(projection), callers: [self()])
      )

      assert :ok =
               EventStore.await_subscriber(
                 EventStore.in_sandbox(projection),
                 ctx.work_order_id,
                 version
               )
    end
  end

  test "loading a Work Order skips a stored retired event", ctx do
    store_retired(ctx.work_order_id, "work_item.profile_changed")

    assert {:ok, _work_order, _version} =
             commit_work_item(worker_scope(ctx.root), ctx.root, %{"understanding" => "OK"})
  end

  test "loading a Work Item's Runs skips a stored retired event", ctx do
    store_retired(ctx.root, "runner.run_decided")

    assert %{run: 0} = RunStream.rebuild(ctx.root)
  end
end
