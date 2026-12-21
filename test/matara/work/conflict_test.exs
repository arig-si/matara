defmodule Matara.Work.ConflictTest do
  use Matara.DataCase, async: true

  alias EventSourcing.Aggregate
  alias EventSourcing.AggregateServer
  alias Matara.AcceptanceFixtures
  alias Matara.Accounts
  alias Matara.ByID
  alias Matara.CrossContext
  alias Matara.EventStore
  alias Matara.Revisions
  alias Matara.Work
  alias Matara.Work.Codec
  alias Matara.Work.Events.WorkItemCommitted
  alias Matara.Work.Events.WorkItemPaused
  alias Matara.Work.Events.WorkItemSpendReported
  alias Matara.Work.Partition
  alias Matara.Work.Text
  alias Matara.Work.Views
  alias Matara.Work.WorkOrder

  setup do
    owner = Accounts.scope_for_user(AcceptanceFixtures.user(:owner))
    {:ok, floor} = CrossContext.create_floor(owner, %{"name" => "Conflicts"})
    {:ok, %{data: [group]}} = Revisions.list_groups(owner, floor.default_revision_id, %{})

    {:ok, _} =
      ByID.create_station(owner, floor.default_revision_id, %{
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

    root = work_order.root_work_item_id

    supplier = worker_scope(root)

    %{work_order_id: work_order.id, root: root, supplier: supplier}
  end

  defp commit(ctx), do: Work.commit_work_item(ctx.supplier, ctx.root, %{"understanding" => "OK"})

  defp report_spend(ctx, amount),
    do: Work.report_spend(ctx.supplier, ctx.root, %{"amount_nano" => amount})

  defp compete(ctx, action, texts \\ %{}) do
    aggregate = %Aggregate{
      initial: %WorkOrder{id: ctx.work_order_id},
      apply: &WorkOrder.apply_event/2,
      encode: &Codec.encode/1,
      decode: &Codec.decode/1
    }

    competitor =
      start_supervised!(
        {AggregateServer,
         store: EventStore,
         stream_name: to_string(ctx.work_order_id),
         aggregate: aggregate,
         callers: [self()]}
      )

    AggregateServer.execute(competitor, action,
      partition_id: Partition.id(),
      projections: [&Text.insert(&1, &2, texts), &Views.WorkItem.project/2]
    )
  end

  defp events(ctx) do
    {:ok, recorded} = EventStore.read(to_string(ctx.work_order_id))
    Enum.map(recorded, &Codec.decode/1)
  end

  defp spends(ctx),
    do: for(%WorkItemSpendReported{amount_nano: amount} <- events(ctx), do: amount)

  defp view(ctx), do: Repo.get!(Views.WorkItem, ctx.root)

  test "decides again on the fresh Work Order and returns that decision", ctx do
    {:ok, _work_order, _version} = commit(ctx)

    {:ok, params} = WorkOrder.Params.report_spend(%{"amount_nano" => 80})
    params = Map.merge(params, %{work_item_id: ctx.root, at: DateTime.utc_now()})
    {:ok, _, _} = compete(ctx, &WorkOrder.report_spend(&1, params))

    assert {:ok, work_order, _version} = report_spend(ctx, 30)
    assert %{state: :paused, spent_nano: 110} = work_order.work_items[ctx.root]
    assert spends(ctx) == [80, 30]
    assert %WorkItemPaused{spent_nano: 110} = List.last(events(ctx))
    assert %{state: "paused", spent_nano: 110, own_spend_nano: 110} = view(ctx)
  end

  test "returns the rejection of the fresh Work Order", ctx do
    {params, texts} = Text.refer(%{reasons: "Which door?"}, ctx.work_order_id, [:reasons])

    params =
      Map.merge(params, %{work_item_id: ctx.root, handoff_rounds: 3, at: DateTime.utc_now()})

    {:ok, _, _} = compete(ctx, &WorkOrder.push_back_work_item(&1, params), texts)

    assert {:error, {:rule, "Your push back on Work Item " <> _}} = commit(ctx)
    refute Enum.any?(events(ctx), &match?(%WorkItemCommitted{}, &1))
    assert %{state: "pushed_back", commitment_text_id: nil} = view(ctx)
  end
end
