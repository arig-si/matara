defmodule Matara.Runtime.RunsTest do
  use Matara.DataCase, async: true

  alias Matara.AcceptanceFixtures
  alias Matara.Access.Scope
  alias Matara.Accounts
  alias Matara.ByID
  alias Matara.CrossContext
  alias Matara.EventStore
  alias Matara.EventStore.Subscriber
  alias Matara.Revisions
  alias Matara.Runtime
  alias Matara.Work
  alias Matara.Work.Projections

  @runtime %Scope{kind: :runtime}

  setup do
    owner = Accounts.scope_for_user(AcceptanceFixtures.user(:owner))
    member = Accounts.scope_for_user(AcceptanceFixtures.user(:member))
    {:ok, floor} = CrossContext.create_floor(owner, %{"name" => "Runs"})
    {:ok, %{data: [group]}} = Revisions.list_groups(owner, floor.default_revision_id, %{})

    station = fn name, group_id ->
      {:ok, station} =
        ByID.create_station(owner, floor.default_revision_id, %{
          "group_id" => group_id,
          "name" => name
        })

      station
    end

    {:ok, packing} =
      ByID.create_group(owner, floor.default_revision_id, %{
        "name" => "packing",
        "parent_group_id" => group.id,
        "position" => 1
      })

    lead = station.("lead", group.id)
    {packer, wrapper} = {station.("packer", packing.id), station.("wrapper", packing.id)}

    {:ok, _} =
      ByID.update_group(owner, packing.id, %{
        "root_station_id" => packer.id,
        "position" => 1
      })

    {:ok, submitted} =
      Work.submit_work_order(member, %{
        "floor_id" => floor.id,
        "title" => "Delivery",
        "request" => "Prepare the delivery",
        "budget_nano" => 100
      })

    root = to_string(submitted.root_work_item_id)
    supplier = runner(root, lead.id)

    {:ok, work_order} =
      Work.create_child_work_item(supplier, root, %{
        "title" => "Packing",
        "request" => "Pack it",
        "budget_nano" => 40,
        "supplier" => "packer"
      })

    child = to_string(hd(work_order.work_items[submitted.root_work_item_id].child_ids))
    packer_runner = runner(child, packer.id)

    {:ok, work_order} =
      Work.create_child_work_item(packer_runner, child, %{
        "title" => "Wrapping",
        "request" => "Wrap it",
        "budget_nano" => 10,
        "supplier" => "wrapper"
      })

    {:ok, child_id} = Matara.Work.Ids.parse_work_item_id(child)
    grandchild = to_string(hd(work_order.work_items[child_id].child_ids))

    projections =
      for projection <- [
            Projections.Wanted.projection(),
            Projections.Inbox.projection(),
            Matara.Runtime.Subscribers.RaisedBlockers.subscriber(),
            Matara.Runtime.Subscribers.ClearedBlockers.subscriber()
          ] do
        projection = %{
          projection
          | name: "#{projection.name}_#{System.unique_integer([:positive])}"
        }

        start_supervised!({Subscriber, {projection, callers: [self()]}}, id: projection.name)
        projection
      end

    %{
      owner: owner,
      member: member,
      floor: floor,
      projections: projections,
      streams: [to_string(submitted.id), root, child, grandchild],
      root: root,
      child: child,
      grandchild: grandchild,
      supplier: supplier,
      packer: packer_runner,
      wrapper: runner(grandchild, wrapper.id),
      stations: %{lead: lead, packer: packer, wrapper: wrapper}
    }
  end

  defp runner(work_item_id, station_id), do: worker_scope(to_string(work_item_id), station_id)

  defp settle(ctx) do
    await(ctx)
    await(ctx)
  end

  defp await(ctx) do
    for stream <- ctx.streams, {:ok, [_ | _] = events} <- [EventStore.read(stream)] do
      for projection <- ctx.projections,
          do:
            true =
              EventStore.await_subscriber(projection, stream, length(events)) in [
                :ok,
                {:error, :event_not_found}
              ]
    end

    :ok
  end

  defp runs(ctx) do
    settle(ctx)
    {:ok, %{data: runs}} = Runtime.list_runs(@runtime, ctx.floor.id, %{})
    Map.new(runs, &{&1.work_item_id, &1})
  end

  defp wanted(runs, id), do: Map.take(runs[id].wanted, ~w(value ask_id reason detail))

  defp running, do: %{"value" => "running", "ask_id" => nil, "reason" => nil, "detail" => nil}
  defp budget, do: %{"value" => "idle", "ask_id" => nil, "reason" => "budget", "detail" => nil}

  defp crash(id, crashes),
    do:
      Runtime.report_actual(@runtime, id, %{
        "value" => "crashed",
        "crashes" => crashes,
        "run" => 0
      })

  test "lists the Runs of a Floor with what is wanted and what the runtime reported", ctx do
    {:ok, _} = Runtime.report_actual(@runtime, ctx.child, %{"value" => "running", "run" => 0})
    runs = runs(ctx)

    assert runs |> Map.keys() |> Enum.sort() == Enum.sort([ctx.root, ctx.child, ctx.grandchild])

    assert %{
             supplying_station_id: station_id,
             station_name: "packer",
             profile: _profile,
             image: nil,
             wanted: %{"value" => "running", "run" => 0, "since" => since},
             actual: %{"value" => "running", "run" => 0}
           } = runs[ctx.child]

    assert station_id == ctx.stations.packer.id
    assert {:ok, _at, 0} = DateTime.from_iso8601(since)
    assert runs[ctx.root].actual == nil

    {:ok, other} = CrossContext.create_floor(ctx.owner, %{"name" => "Elsewhere"})
    assert {:ok, %{data: [], next_after: nil}} = Runtime.list_runs(@runtime, other.id, %{})
  end

  test "pages the Runs by Work Item", ctx do
    settle(ctx)
    ids = Enum.sort([ctx.root, ctx.child, ctx.grandchild])

    assert {:ok, %{data: [first, second], next_after: after_id}} =
             Runtime.list_runs(@runtime, ctx.floor.id, %{"limit" => 2})

    assert {:ok, %{data: [third], next_after: nil}} =
             Runtime.list_runs(@runtime, ctx.floor.id, %{"limit" => 2, "after" => after_id})

    assert Enum.map([first, second, third], & &1.work_item_id) == ids
  end

  test "lists the Runs only for the runtime, and only of a Floor that exists", ctx do
    assert {:error, :forbidden} = Runtime.list_runs(ctx.owner, ctx.floor.id, %{})
    assert {:error, :forbidden} = Runtime.list_runs(ctx.supplier, ctx.floor.id, %{})
    assert {:error, :not_found} = Runtime.list_runs(@runtime, Ecto.UUID.generate(), %{})
  end

  test "a paused Work Item stops the work below it, which may still be cancelled", ctx do
    {:ok, _} = Work.commit_work_item(ctx.packer, ctx.child, %{"understanding" => "OK"})
    {:ok, _} = Work.report_spend(ctx.packer, ctx.child, %{"amount_nano" => 40})
    runs = runs(ctx)

    assert wanted(runs, ctx.child) == budget()
    assert wanted(runs, ctx.grandchild) == budget()
    assert wanted(runs, ctx.root) == running()

    {:ok, _} =
      Runtime.report_actual(@runtime, ctx.grandchild, %{"value" => "running", "run" => 0})

    {:ok, _} =
      Work.cancel_work_item(ctx.packer, ctx.grandchild, %{"reason" => "Not needed"})

    runs = runs(ctx)
    assert runs[ctx.grandchild].wanted["value"] == "stopped"

    {:ok, _} = Work.change_budget(ctx.supplier, ctx.child, %{"delta_nano" => 10})
    assert wanted(runs(ctx), ctx.child) == running()
  end

  test "a blocked runner is wanted idle and its customer is told, until a retry", ctx do
    {:ok, _} = Work.post_ask(ctx.packer, ctx.child, %{"text" => "Which box?", "wait" => true})
    for crashes <- 1..3, do: {:ok, _} = crash(ctx.child, crashes)
    runs = runs(ctx)

    assert wanted(runs, ctx.child) == %{
             "value" => "idle",
             "ask_id" => nil,
             "reason" => "held_crashes",
             "detail" => "crashed 3 times in a row"
           }

    assert {:ok, %{entries: [ask, blocked]}} = Work.list_unread_entries(ctx.supplier, ctx.root)
    assert ask.text =~ "Which box?"

    assert blocked.text =~
             "The Worker of Work Item #{ctx.child} is blocked (crashes), and it raised a Blocker"

    {:ok, _} = Runtime.retry_runner(ctx.owner, ctx.child, %{"reason" => "Fixed"})

    assert %{"value" => "idle", "reason" => "ask", "ask_id" => "ask_" <> _} =
             wanted(runs(ctx), ctx.child)

    {:ok, _} = Work.mark_entries_read(ctx.supplier, ctx.root, blocked.position)
    assert {:ok, %{entries: []}} = Work.list_unread_entries(ctx.supplier, ctx.root)
  end
end
