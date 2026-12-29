defmodule Matara.Work.Projections.WorkItemsTest do
  use ExUnit.Case, async: true

  alias Ecto.Multi
  alias Matara.Ids
  alias Matara.Work
  alias Matara.Work.Events.WorkItemAccepted
  alias Matara.Work.Events.WorkItemAmended
  alias Matara.Work.Events.WorkItemBudgetChanged
  alias Matara.Work.Events.WorkItemCancelled
  alias Matara.Work.Events.WorkItemCommitted
  alias Matara.Work.Events.WorkItemCreated
  alias Matara.Work.Events.WorkItemPaused
  alias Matara.Work.Events.WorkItemPushedBack
  alias Matara.Work.Events.WorkItemRejected
  alias Matara.Work.Events.WorkItemResumed
  alias Matara.Work.Events.WorkItemReturned
  alias Matara.Work.Events.WorkItemSpendReported
  alias Matara.Work.Events.WorkItemWorkerAssigned
  alias Matara.Work.Events.WorkItemWorkerGone
  alias Matara.Work.Events.WorkItemWorkerStarted
  alias Matara.Work.Events.WorkOrderCreated
  alias Matara.Work.Events.WorkOrderSubmitted
  alias Matara.Work.History
  alias Matara.Work.Projections
  alias Matara.Work.Views.WorkItem

  setup do
    %{work_order_id: Ids.new_work_order_id(), id: Ids.new_work_item_id()}
  end

  test "inserts the Work Item when it is created", %{work_order_id: work_order_id, id: id} do
    station_id = Ecto.UUID.generate()
    [request, acceptance] = [Ecto.UUID.generate(), Ecto.UUID.generate()]

    event = %WorkItemCreated{
      work_item_id: id,
      work_order_id: work_order_id,
      station_id: station_id,
      title: "Delivery",
      request_text_id: request,
      acceptance_text_id: acceptance,
      budget_nano: 100,
      state: :in_handoff,
      created_at: ~U[2026-12-21 10:00:00.000000Z]
    }

    assert [{{WorkItem, ^id, :created}, {:insert, changeset, opts}}] =
             project(event)

    assert %WorkItem{
             id: ^id,
             work_order_id: ^work_order_id,
             station_id: ^station_id,
             title: "Delivery",
             request_text_id: ^request,
             acceptance_text_id: ^acceptance,
             budget_nano: 100,
             created_at: ~U[2026-12-21 10:00:00.000000Z],
             state_changed_at: ~U[2026-12-21 10:00:00.000000Z]
           } = Ecto.Changeset.apply_changes(changeset)

    assert opts[:on_conflict] == :nothing
  end

  test "leaves the Multi unchanged for events it does not use", ctx do
    multi = Multi.put(Multi.new(), :before, 1)

    for event <- [
          %WorkOrderCreated{work_order_id: ctx.work_order_id},
          %WorkOrderSubmitted{work_order_id: ctx.work_order_id, root_work_item_id: ctx.id}
        ] do
      assert Projections.WorkItems.projection().project.(multi, event) == multi
    end
  end

  test "tells the Work Order pages and who reads Work Items after one changes", ctx do
    Work.subscribe_work_item_views()
    Phoenix.PubSub.subscribe(Matara.PubSub, History.topic(to_string(ctx.work_order_id)))

    event = %WorkItemCommitted{work_item_id: ctx.id, work_order_id: ctx.work_order_id}
    steps = Multi.to_list(changed(event))

    changes =
      for key <- [:work_order_id, :work_item_id],
          {:put, id} = steps[key],
          into: %{},
          do: {key, id}

    Projections.WorkItems.projection().after_commit.(changes)

    assert_received {:work_order_history, _id}
    id = to_string(ctx.id)
    assert_received {:work_item_view, ^id}
  end

  defp changed(event), do: Projections.WorkItems.projection().project.(Multi.new(), event)

  defp project(event),
    do: event |> changed() |> Multi.to_list() |> Keyword.drop([:work_order_id, :work_item_id])

  defp update(event) do
    assert [{{WorkItem, id, step}, {:update_all, query, [set: changes], []}}] =
             project(event)

    assert id == event.work_item_id
    assert inspect(query) =~ "where: w0.id == ^"
    {step, changes}
  end

  test "follows the Work Item through handoff, review and cancel", %{work_order_id: wo, id: id} do
    ids = %{work_order_id: wo, work_item_id: id}
    [text, other] = [Ecto.UUID.generate(), Ecto.UUID.generate()]
    at = DateTime.utc_now()

    for {event, step, changes} <- [
          {%WorkItemCommitted{committed_at: at, understanding_text_id: text, state: :in_work},
           :committed, [state: "in_work", commitment_text_id: text, state_changed_at: at]},
          {%WorkItemPushedBack{
             pushed_back_at: at,
             reasons_text_id: text,
             round: 2,
             rounds: 5,
             state: :pushed_back
           }, :pushed_back, [state: "pushed_back", push_back_count: 2, state_changed_at: at]},
          {%WorkItemAmended{
             amended_at: at,
             reply_text_id: text,
             acceptance_text_id: other,
             rounds_reset: false,
             state: :in_handoff
           }, :amended, [state: "in_handoff", acceptance_text_id: other, state_changed_at: at]},
          {%WorkItemAmended{
             amended_at: at,
             reply_text_id: text,
             request_text_id: other,
             rounds_reset: false,
             state: :in_handoff
           }, :amended, [state: "in_handoff", request_text_id: other, state_changed_at: at]},
          {%WorkItemAmended{
             amended_at: at,
             reply_text_id: text,
             title: "Delivery home",
             rounds_reset: true,
             state: :in_handoff
           }, :amended,
           [
             state: "in_handoff",
             title: "Delivery home",
             push_back_count: 0,
             commitment_text_id: nil,
             state_changed_at: at
           ]},
          {%WorkItemReturned{
             returned_at: at,
             result_text_id: text,
             attempt: 2,
             state: :in_review
           }, :returned,
           [state: "in_review", result_text_id: text, returned_attempt: 2, state_changed_at: at]},
          {%WorkItemAccepted{accepted_at: at, attempt: 2, state: :accepted}, :accepted,
           [
             state: "accepted",
             ended_at: at,
             worker_state: nil,
             state_changed_at: at,
             worker_state_changed_at: at
           ]},
          {%WorkItemRejected{rejected_at: at, reason_text_id: text, attempt: 1, state: :in_work},
           :rejected, [state: "in_work", attempt: 2, state_changed_at: at]},
          {%WorkItemCancelled{cancelled_at: at, reason_text_id: text, state: :cancelled},
           :cancelled,
           [
             state: "cancelled",
             ended_at: at,
             worker_state: nil,
             state_changed_at: at,
             worker_state_changed_at: at
           ]}
        ] do
      assert event |> struct!(ids) |> update() == {step, changes}
    end
  end

  test "stores the state of the Worker lifecycle", %{work_order_id: wo, id: id} do
    ids = %{work_order_id: wo, work_item_id: id}
    at = DateTime.utc_now()

    for {event, step, changes} <- [
          {%WorkItemWorkerAssigned{worker: "worker:1", worker_reference: "a", assigned_at: at},
           :worker_assigned,
           [
             worker: "worker:1",
             worker_reference: "a",
             worker_state: :assigned,
             worker_state_changed_at: at
           ]},
          {%WorkItemWorkerStarted{worker_reference: "a", started_at: at}, :worker_started,
           [worker_state: :working, worker_state_changed_at: at]},
          {%WorkItemWorkerGone{worker_reference: "a", reason: "Lost", gone_at: at}, :worker_gone,
           [
             worker: nil,
             worker_reference: nil,
             worker_state: :waiting,
             worker_state_changed_at: at
           ]}
        ] do
      assert event |> struct!(ids) |> update() == {step, changes}
    end
  end

  test "follows the budget and the paused state", %{work_order_id: wo, id: id} do
    ids = %{work_order_id: wo, work_item_id: id}
    at = DateTime.utc_now()

    for {event, step, changes} <- [
          {%WorkItemBudgetChanged{delta_nano: 10, old_nano: 40, new_nano: 50}, :budget_changed,
           [budget_nano: 50]},
          {%WorkItemPaused{paused_at: at, spent_nano: 40, budget_nano: 40, state: :paused},
           :paused, [state: "paused", state_changed_at: at]},
          {%WorkItemResumed{resumed_at: at, spent_nano: 40, budget_nano: 50, state: :in_work},
           :resumed, [state: "in_work", state_changed_at: at]}
        ] do
      assert event |> struct!(ids) |> update() == {step, changes}
    end
  end

  test "adds spend to the Work Item and to every Work Item above it", ctx do
    event = %WorkItemSpendReported{
      work_item_id: ctx.id,
      work_order_id: ctx.work_order_id,
      amount_nano: 25
    }

    id = ctx.id

    assert [
             {{WorkItem, ^id, :spend_reported},
              {:update_all, own, [inc: [own_spend_nano: 25]], []}},
             {{WorkItem, ^id, :spent}, {:update_all, line, [inc: [spent_nano: 25]], []}}
           ] = project(event)

    assert inspect(own) =~ "where: w0.id == ^"
    assert inspect(line) =~ "WITH RECURSIVE"
  end

  test "inserts a child Work Item with its parent and customer Station", ctx do
    parent_id = Ids.new_work_item_id()
    customer_station_id = Ecto.UUID.generate()

    event = %WorkItemCreated{
      work_item_id: ctx.id,
      work_order_id: ctx.work_order_id,
      parent_id: parent_id,
      station_id: Ecto.UUID.generate(),
      customer_station_id: customer_station_id
    }

    assert [{_name, {:insert, changeset, _opts}}] =
             project(event)

    assert %WorkItem{parent_id: ^parent_id, customer_station_id: ^customer_station_id} =
             Ecto.Changeset.apply_changes(changeset)
  end

  test "starts a created Work Item in handoff on its first attempt", ctx do
    event = %WorkItemCreated{
      work_item_id: ctx.id,
      work_order_id: ctx.work_order_id,
      state: :in_handoff
    }

    assert [{_name, {:insert, changeset, _opts}}] =
             project(event)

    assert %WorkItem{state: "in_handoff", attempt: 1, push_back_count: 0} =
             Ecto.Changeset.apply_changes(changeset)
  end
end
