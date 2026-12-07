defmodule Matara.Work.Evented.RunsTest do
  use Matara.DataCase, async: true

  alias Matara.{AcceptanceFixtures, Accounts, CrossContext, EventStore, Revisions}
  alias Matara.Access.Scope
  alias Matara.EventStore.Projection
  alias Matara.Work.Evented
  alias Matara.Work.Evented.{InboxProjection, WantedProjection}

  @runtime %Scope{kind: :runtime}

  setup do
    owner = Accounts.scope_for_user(AcceptanceFixtures.person(:owner))
    member = Accounts.scope_for_user(AcceptanceFixtures.person(:member))
    {:ok, floor} = CrossContext.create_floor(owner, %{"name" => "Runs"})
    {:ok, %{data: [group]}} = Revisions.list_groups(owner, floor.default_revision_id, %{})

    station = fn name, group_id ->
      {:ok, station} =
        Revisions.create_station(owner, floor.default_revision_id, %{
          "group_id" => group_id,
          "name" => name
        })

      station
    end

    {:ok, packing} =
      Revisions.create_group(owner, floor.default_revision_id, %{
        "name" => "packing",
        "parent_group_id" => group.id,
        "position" => 1
      })

    lead = station.("lead", group.id)
    {packer, wrapper} = {station.("packer", packing.id), station.("wrapper", packing.id)}

    {:ok, _} =
      Revisions.update_group(owner, packing.id, %{
        "root_station_id" => packer.id,
        "position" => 1
      })

    {:ok, submitted} =
      Evented.submit_work_order(member, %{
        "floor_id" => floor.id,
        "title" => "Delivery",
        "request" => "Prepare the delivery",
        "budget_nano" => 100
      })

    root = to_string(submitted.root_work_item_id)
    supplier = runner(root, lead.id)

    {:ok, work_order} =
      Evented.create_child_work_item(supplier, root, %{
        "title" => "Packing",
        "request" => "Pack it",
        "budget_nano" => 40,
        "supplier" => "packer"
      })

    child = to_string(hd(work_order.work_items[submitted.root_work_item_id].child_ids))
    packer_runner = runner(child, packer.id)

    {:ok, work_order} =
      Evented.create_child_work_item(packer_runner, child, %{
        "title" => "Wrapping",
        "request" => "Wrap it",
        "budget_nano" => 10,
        "supplier" => "wrapper"
      })

    {:ok, child_id} = Matara.Work.Ids.parse_work_item_id(child)
    grandchild = to_string(hd(work_order.work_items[child_id].child_ids))

    projections =
      for projection <- [WantedProjection.projection(), InboxProjection.projection()] do
        projection = %{
          projection
          | name: "#{projection.name}_#{System.unique_integer([:positive])}"
        }

        start_supervised!({Projection, {projection, callers: [self()]}}, id: projection.name)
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

  defp runner(work_item_id, station_id),
    do: %Scope{kind: :runner, subject_id: to_string(work_item_id), station_id: station_id}

  defp settle(ctx) do
    for stream <- ctx.streams, {:ok, [_ | _] = events} <- [EventStore.read(stream)] do
      for projection <- ctx.projections,
          do: :ok = EventStore.await_projection(projection, stream, length(events))
    end

    :ok
  end

  defp runs(ctx) do
    settle(ctx)
    {:ok, %{data: runs}} = Evented.list_runs(@runtime, ctx.floor.id, %{})
    Map.new(runs, &{&1.work_item_id, &1})
  end

  defp wanted(runs, id), do: Map.take(runs[id].wanted, ~w(value ask_id reason detail))

  defp running, do: %{"value" => "running", "ask_id" => nil, "reason" => nil, "detail" => nil}
  defp budget, do: %{"value" => "idle", "ask_id" => nil, "reason" => "budget", "detail" => nil}

  defp crash(id, crashes),
    do:
      Evented.report_actual(@runtime, id, %{
        "value" => "crashed",
        "crashes" => crashes,
        "run" => 0
      })

  test "lists the Runs of a Floor with what is wanted and what the runtime reported", ctx do
    {:ok, _} = Evented.report_actual(@runtime, ctx.child, %{"value" => "running", "run" => 0})
    runs = runs(ctx)

    assert Map.keys(runs) |> Enum.sort() == Enum.sort([ctx.root, ctx.child, ctx.grandchild])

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
    assert {:ok, %{data: [], next_after: nil}} = Evented.list_runs(@runtime, other.id, %{})
  end

  test "pages the Runs by Work Item", ctx do
    settle(ctx)
    ids = Enum.sort([ctx.root, ctx.child, ctx.grandchild])

    assert {:ok, %{data: [first, second], next_after: after_id}} =
             Evented.list_runs(@runtime, ctx.floor.id, %{"limit" => 2})

    assert {:ok, %{data: [third], next_after: nil}} =
             Evented.list_runs(@runtime, ctx.floor.id, %{"limit" => 2, "after" => after_id})

    assert Enum.map([first, second, third], & &1.work_item_id) == ids
  end

  test "lists the Runs only for the runtime, and only of a Floor that exists", ctx do
    assert {:error, :forbidden} = Evented.list_runs(ctx.owner, ctx.floor.id, %{})
    assert {:error, :forbidden} = Evented.list_runs(ctx.supplier, ctx.floor.id, %{})
    assert {:error, :not_found} = Evented.list_runs(@runtime, Ecto.UUID.generate(), %{})
  end

  test "a paused Work Item stops the work below it, which may still be cancelled", ctx do
    {:ok, _} = Evented.commit_work_item(ctx.packer, ctx.child, %{"understanding" => "OK"})
    {:ok, _} = Evented.report_spend(ctx.packer, ctx.child, %{"amount_nano" => 40})
    runs = runs(ctx)

    assert wanted(runs, ctx.child) == budget()
    assert wanted(runs, ctx.grandchild) == budget()
    assert wanted(runs, ctx.root) == running()

    {:ok, _} =
      Evented.cancel_work_item(ctx.packer, ctx.grandchild, %{"reason" => "Not needed"})

    runs = runs(ctx)
    assert runs[ctx.grandchild].wanted["value"] == "stopped"

    {:ok, _} = Evented.change_budget(ctx.supplier, ctx.child, %{"delta_nano" => 10})
    assert wanted(runs(ctx), ctx.child) == running()
  end

  test "a held runner is wanted idle and its customer is told, until a retry", ctx do
    {:ok, _} = Evented.ask(ctx.packer, ctx.child, %{"text" => "Which box?", "wait" => true})
    for crashes <- 1..3, do: {:ok, _} = crash(ctx.child, crashes)
    runs = runs(ctx)

    assert wanted(runs, ctx.child) == %{
             "value" => "idle",
             "ask_id" => nil,
             "reason" => "held_crashes",
             "detail" => "crashed 3 times in a row"
           }

    assert {:ok, %{entries: [ask, held]}} = Evented.list_unread_entries(ctx.supplier, ctx.root)
    assert ask.text =~ "Which box?"

    assert held.text =~
             "The Station supplying Work Item #{ctx.child} kept crashing on it, and it is on hold until you decide."

    {:ok, _} = Evented.retry_runner(ctx.owner, ctx.child, %{"reason" => "Fixed"})

    assert %{"value" => "idle", "reason" => "ask", "ask_id" => "ask_" <> _} =
             wanted(runs(ctx), ctx.child)

    {:ok, _} = Evented.mark_entries_read(ctx.supplier, ctx.root, held.position)
    assert {:ok, %{entries: []}} = Evented.list_unread_entries(ctx.supplier, ctx.root)
  end
end
