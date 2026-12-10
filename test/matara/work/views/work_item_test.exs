defmodule Matara.Work.Views.WorkItemTest do
  use ExUnit.Case, async: true

  alias Ecto.Multi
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
  alias Matara.Work.Events.WorkOrderCreated
  alias Matara.Work.Events.WorkOrderSubmitted
  alias Matara.Work.Ids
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
      profile: "default",
      budget_nano: 100,
      state: :in_handoff
    }

    assert [{{WorkItem, ^id, :created}, {:insert, changeset, opts}}] =
             Multi.new() |> WorkItem.project(event) |> Multi.to_list()

    assert %WorkItem{
             id: ^id,
             work_order_id: ^work_order_id,
             station_id: ^station_id,
             title: "Delivery",
             request_text_id: ^request,
             acceptance_text_id: ^acceptance,
             profile: "default",
             budget_nano: 100,
             created_at: %DateTime{} = created_at,
             state_changed_at: created_at
           } = Ecto.Changeset.apply_changes(changeset)

    assert opts[:on_conflict] == :nothing
  end

  test "leaves the Multi unchanged for events it does not use", ctx do
    multi = Multi.put(Multi.new(), :before, 1)

    for event <- [
          %WorkOrderCreated{work_order_id: ctx.work_order_id},
          %WorkOrderSubmitted{work_order_id: ctx.work_order_id, root_work_item_id: ctx.id}
        ] do
      assert WorkItem.project(multi, event) == multi
    end
  end

  defp update(event) do
    assert [{{WorkItem, id, step}, {:update_all, query, [set: changes], []}}] =
             Multi.new() |> WorkItem.project(event) |> Multi.to_list()

    assert id == event.work_item_id
    assert inspect(query) =~ "where: w0.id == ^"
    {step, changes}
  end

  defp without_time({step, changes}) do
    {step,
     Enum.map(changes, fn
       {:ended_at, %DateTime{}} -> {:ended_at, :now}
       {:state_changed_at, %DateTime{}} -> {:state_changed_at, :now}
       change -> change
     end)}
  end

  test "follows the Work Item through handoff, review and cancel", %{work_order_id: wo, id: id} do
    ids = %{work_order_id: wo, work_item_id: id}
    [text, other] = [Ecto.UUID.generate(), Ecto.UUID.generate()]

    for {event, step, changes} <- [
          {%WorkItemCommitted{understanding_text_id: text, state: :in_work}, :committed,
           [state: "in_work", commitment_text_id: text, state_changed_at: :now]},
          {%WorkItemPushedBack{reasons_text_id: text, round: 2, rounds: 5, state: :pushed_back},
           :pushed_back, [state: "pushed_back", push_back_count: 2, state_changed_at: :now]},
          {%WorkItemAmended{
             reply_text_id: text,
             acceptance_text_id: other,
             rounds_reset: false,
             state: :in_handoff
           }, :amended, [state: "in_handoff", acceptance_text_id: other, state_changed_at: :now]},
          {%WorkItemAmended{
             reply_text_id: text,
             request_text_id: other,
             rounds_reset: false,
             state: :in_handoff
           }, :amended, [state: "in_handoff", request_text_id: other, state_changed_at: :now]},
          {%WorkItemAmended{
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
             state_changed_at: :now
           ]},
          {%WorkItemReturned{result_text_id: text, attempt: 2, state: :in_review}, :returned,
           [state: "in_review", result_text_id: text, returned_attempt: 2, state_changed_at: :now]},
          {%WorkItemAccepted{attempt: 2, state: :accepted}, :accepted,
           [state: "accepted", ended_at: :now, state_changed_at: :now]},
          {%WorkItemRejected{reason_text_id: text, attempt: 1, state: :in_work}, :rejected,
           [state: "in_work", attempt: 2, state_changed_at: :now]},
          {%WorkItemCancelled{reason_text_id: text, state: :cancelled}, :cancelled,
           [state: "cancelled", ended_at: :now, state_changed_at: :now]}
        ] do
      assert event |> struct!(ids) |> update() |> without_time() == {step, changes}
    end
  end

  test "follows the budget and the paused state", %{work_order_id: wo, id: id} do
    ids = %{work_order_id: wo, work_item_id: id}

    for {event, step, changes} <- [
          {%WorkItemBudgetChanged{delta_nano: 10, old_nano: 40, new_nano: 50}, :budget_changed,
           [budget_nano: 50]},
          {%WorkItemPaused{spent_nano: 40, budget_nano: 40, state: :paused}, :paused,
           [state: "paused", state_changed_at: :now]},
          {%WorkItemResumed{spent_nano: 40, budget_nano: 50, state: :in_work}, :resumed,
           [state: "in_work", state_changed_at: :now]}
        ] do
      assert event |> struct!(ids) |> update() |> without_time() == {step, changes}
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
           ] = Multi.new() |> WorkItem.project(event) |> Multi.to_list()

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
             Multi.new() |> WorkItem.project(event) |> Multi.to_list()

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
             Multi.new() |> WorkItem.project(event) |> Multi.to_list()

    assert %WorkItem{state: "in_handoff", attempt: 1, push_back_count: 0} =
             Ecto.Changeset.apply_changes(changeset)
  end
end
