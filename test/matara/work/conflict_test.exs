defmodule Matara.Work.ConflictTest do
  use Matara.DataCase, async: true

  alias Matara.AcceptanceFixtures
  alias Matara.Access.Scope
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
  alias Matara.Work.Views

  setup do
    owner = Accounts.scope_for_user(AcceptanceFixtures.user(:owner))
    {:ok, floor} = CrossContext.create_floor(owner, %{"name" => "Conflicts"})
    {:ok, %{data: [group]}} = Revisions.list_groups(owner, floor.default_revision_id, %{})

    {:ok, station} =
      ByID.create_station(owner, floor.default_revision_id, %{
        "group_id" => group.id,
        "name" => "lead"
      })

    {:ok, work_order} =
      Work.submit_work_order(owner, %{
        "floor_id" => floor.id,
        "title" => "Delivery",
        "request" => "Prepare the delivery",
        "budget_nano" => 100
      })

    root = work_order.root_work_item_id

    supplier = %Scope{
      kind: :runner,
      subject_id: to_string(root),
      station_id: station.id
    }

    %{work_order_id: work_order.id, root: root, supplier: supplier}
  end

  defp commit(ctx), do: Work.commit_work_item(ctx.supplier, ctx.root, %{"understanding" => "OK"})

  defp report_spend(ctx, amount),
    do: Work.report_spend(ctx.supplier, ctx.root, %{"amount_nano" => amount})

  defp racing(times, competing, command) do
    handler_id = make_ref()
    left = :counters.new(1, [])
    :counters.add(left, 1, times)

    :ok =
      :telemetry.attach(
        handler_id,
        [:matara, :repo, :query],
        &__MODULE__.compete_after_stream_read/4,
        %{test: self(), left: left, competing: competing}
      )

    try do
      command.()
    after
      :telemetry.detach(handler_id)
    end
  end

  def compete_after_stream_read(
        _event,
        _measurements,
        %{source: "event_store_stream_events"},
        %{test: test} = race
      )
      when self() == test do
    if !Process.get(:competing) and :counters.get(race.left, 1) > 0 do
      :counters.sub(race.left, 1, 1)
      Process.put(:competing, true)
      send(test, {:competed, race.competing.()})
      Process.delete(:competing)
    end
  end

  def compete_after_stream_read(_event, _measurements, _metadata, _race), do: :ok

  defp competitions(results \\ []) do
    receive do
      {:competed, result} -> competitions([result | results])
    after
      0 -> Enum.reverse(results)
    end
  end

  defp events(ctx) do
    {:ok, recorded} = EventStore.read(to_string(ctx.work_order_id))
    Enum.map(recorded, &Codec.decode/1)
  end

  defp spends(ctx),
    do: for(%WorkItemSpendReported{amount_nano: amount} <- events(ctx), do: amount)

  defp view(ctx), do: Repo.get!(Views.WorkItem, ctx.root)

  test "decides again on the fresh Work Order and returns that decision", ctx do
    {:ok, _} = commit(ctx)

    assert {:ok, work_order} =
             racing(1, fn -> report_spend(ctx, 80) end, fn -> report_spend(ctx, 30) end)

    assert [{:ok, _}] = competitions()
    assert %{state: :paused, spent_nano: 110} = work_order.work_items[ctx.root]
    assert spends(ctx) == [80, 30]
    assert %WorkItemPaused{spent_nano: 110} = List.last(events(ctx))
    assert %{state: "paused", spent_nano: 110, own_spend_nano: 110} = view(ctx)
  end

  test "returns the rejection of the fresh Work Order", ctx do
    push_back = fn ->
      Work.push_back_work_item(ctx.supplier, ctx.root, %{"reasons" => "Which door?"})
    end

    assert {:error, {:rule, "Your push back on Work Item " <> _}} =
             racing(1, push_back, fn -> commit(ctx) end)

    assert [{:ok, _}] = competitions()
    refute Enum.any?(events(ctx), &match?(%WorkItemCommitted{}, &1))
    assert %{state: "pushed_back", commitment_text_id: nil} = view(ctx)
  end

  test "succeeds on the third attempt", ctx do
    {:ok, _} = commit(ctx)

    assert {:ok, work_order} =
             racing(2, fn -> report_spend(ctx, 1) end, fn -> report_spend(ctx, 10) end)

    assert [{:ok, _}, {:ok, _}] = competitions()
    assert %{spent_nano: 12} = work_order.work_items[ctx.root]
    assert spends(ctx) == [1, 1, 10]
  end

  test "returns the version conflict after three attempts", ctx do
    {:ok, _} = commit(ctx)

    assert {:error, :wrong_expected_version} =
             racing(10, fn -> report_spend(ctx, 1) end, fn -> report_spend(ctx, 10) end)

    assert [{:ok, _}, {:ok, _}, {:ok, _}] = competitions()
    assert spends(ctx) == [1, 1, 1]
    assert %{spent_nano: 3} = view(ctx)
  end
end
