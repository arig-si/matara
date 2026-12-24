defmodule Matara.Work.WorkOrder do
  @moduledoc false

  alias Matara.Input
  alias Matara.Money
  alias Matara.Work.Events.AskAnswered
  alias Matara.Work.Events.AskAsked
  alias Matara.Work.Events.AskClosed
  alias Matara.Work.Events.BlockerCleared
  alias Matara.Work.Events.BlockerRaised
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
  alias Matara.Work.Events.WorkOrderCreated
  alias Matara.Work.Events.WorkOrderSubmitted
  alias Matara.Work.Events.WorkPartCreated
  alias Matara.Work.Events.WorkPartUpdated
  alias Matara.Work.WorkOrder.Ask
  alias Matara.Work.WorkOrder.WorkItem
  alias Matara.Work.WorkOrder.WorkPart

  @work_item_changes [
    WorkItemAccepted,
    WorkItemAmended,
    WorkItemBudgetChanged,
    WorkItemCancelled,
    WorkItemCommitted,
    WorkItemPaused,
    WorkItemPushedBack,
    WorkItemRejected,
    WorkItemResumed,
    WorkItemReturned,
    WorkItemWorkerAssigned
  ]

  defstruct [
    :id,
    :floor_id,
    :revision_id,
    :customer_id,
    :due_on,
    :submitted_by_user_id,
    :root_work_item_id,
    status: :new,
    work_items: %{},
    asks: %{},
    blockers: %{},
    work_parts: %{}
  ]

  def submit_work_order(%__MODULE__{status: :new} = work_order, params) do
    root = %WorkItem{id: params.root_work_item_id}

    {:ok,
     [
       work_order_created(work_order, params),
       work_order_submitted(work_order, params),
       work_item_created(work_order, root, params)
     ]}
  end

  def submit_work_order(%__MODULE__{}, _params),
    do: {:error, {:conflict, "the Work Order is not new"}}

  def commit_work_item(%__MODULE__{} = work_order, params) do
    with {:ok, item} <- fetch_work_item(work_order, params.work_item_id),
         :ok <- WorkItem.check(item, :commit) do
      {:ok,
       check_budget(work_order, item, [work_item_committed(work_order, item, params)], params.at)}
    end
  end

  def push_back_work_item(%__MODULE__{} = work_order, params) do
    with {:ok, item} <- fetch_work_item(work_order, params.work_item_id),
         :ok <- WorkItem.check(item, :push_back),
         :ok <- check_rounds(item, params.handoff_rounds) do
      {:ok, [work_item_pushed_back(work_order, item, params)]}
    end
  end

  def amend_work_item(%__MODULE__{} = work_order, params) do
    with {:ok, item} <- fetch_work_item(work_order, params.work_item_id),
         :ok <- check_parent_not_paused(work_order, item),
         :ok <- WorkItem.check(item, :amend) do
      {:ok, [work_item_amended(work_order, item, params)]}
    end
  end

  def return_work_item(%__MODULE__{} = work_order, params) do
    with {:ok, item} <- fetch_work_item(work_order, params.work_item_id),
         :ok <- WorkItem.check(item, :return),
         :ok <- work_order |> work_parts(item.id) |> WorkPart.check_closed(),
         :ok <- WorkItem.check_attachments(item, attachments(params)) do
      {:ok, [work_item_returned(work_order, item, params)]}
    end
  end

  def upsert_work_parts(%__MODULE__{} = work_order, params) do
    with {:ok, item} <- fetch_work_item(work_order, params.work_item_id),
         :ok <- WorkItem.check(item, :upsert_work_parts),
         {:ok, events} <- upsert_each_part(work_order, item, params),
         :ok <-
           work_order
           |> apply_events(events)
           |> work_parts(item.id)
           |> WorkPart.check_dependencies() do
      {:ok, events}
    end
  end

  def assign_worker(%__MODULE__{} = work_order, params) do
    with {:ok, item} <- fetch_work_item(work_order, params.work_item_id),
         :ok <- WorkItem.check(item, :assign_worker) do
      if item.worker == params.worker,
        do: {:ok, []},
        else: {:ok, [work_item_worker_assigned(work_order, item, params)]}
    end
  end

  def raise_blocker(%__MODULE__{} = work_order, params) do
    with {:ok, item} <- fetch_work_item(work_order, params.work_item_id),
         :ok <- WorkItem.check(item, :raise_blocker) do
      if Map.has_key?(work_order.blockers, params.blocker_id),
        do: {:ok, []},
        else: {:ok, [blocker_raised(work_order, item, params)]}
    end
  end

  def clear_blocker(%__MODULE__{} = work_order, params) do
    case work_order.blockers[params.blocker_id] do
      %{work_item_id: item_id, open?: true} when item_id == params.work_item_id ->
        {:ok, [blocker_cleared(work_order, params)]}

      %{work_item_id: item_id} when item_id == params.work_item_id ->
        {:error, {:rule, "Blocker #{params.blocker_id} is already cleared."}}

      _ ->
        {:error,
         {:not_found, "Blocker #{params.blocker_id} is not on Work Item #{params.work_item_id}"}}
    end
  end

  def clear_blockers(%__MODULE__{} = work_order, %{work_item_id: item_id} = params) do
    case for {id, %{work_item_id: ^item_id, open?: true}} <- work_order.blockers, do: id do
      [] ->
        {:error, {:rule, "Work Item #{item_id} has no open Blocker to clear."}}

      ids ->
        {:ok, Enum.map(ids, &blocker_cleared(work_order, Map.put(params, :blocker_id, &1)))}
    end
  end

  def accept_work_item(%__MODULE__{} = work_order, params) do
    with {:ok, item} <- fetch_work_item(work_order, params.work_item_id),
         :ok <- check_parent_not_paused(work_order, item),
         :ok <- WorkItem.check(item, :accept) do
      {:ok,
       Enum.flat_map(
         open_subtree(work_order, item),
         &accept_or_cancel(work_order, &1, item, params)
       )}
    end
  end

  def reject_work_item(%__MODULE__{} = work_order, params) do
    with {:ok, item} <- fetch_work_item(work_order, params.work_item_id),
         :ok <- check_parent_not_paused(work_order, item),
         :ok <- WorkItem.check(item, :reject) do
      {:ok,
       check_budget(work_order, item, [work_item_rejected(work_order, item, params)], params.at)}
    end
  end

  def create_child_work_item(%__MODULE__{} = work_order, params) do
    with {:ok, parent} <- fetch_work_item(work_order, params.work_item_id),
         :ok <- WorkItem.check(parent, :create_child),
         :ok <- WorkItem.check_attachments(parent, attachments(params)),
         :ok <- check_unallocated(work_order, parent, params.budget_nano, "budget") do
      child = %WorkItem{
        id: params.child_work_item_id,
        parent_id: parent.id,
        customer_station_id: parent.station_id
      }

      {:ok, [work_item_created(work_order, child, params)]}
    end
  end

  def cancel_work_item(%__MODULE__{} = work_order, params) do
    with {:ok, item} <- fetch_work_item(work_order, params.work_item_id),
         :ok <- WorkItem.check(item, :cancel) do
      {:ok,
       Enum.flat_map(open_subtree(work_order, item), fn cancelled ->
         [
           work_item_cancelled(work_order, cancelled, item, params)
           | close_asks(work_order, cancelled, :cancelled)
         ]
       end)}
    end
  end

  def ask(%__MODULE__{} = work_order, params) do
    with {:ok, item} <- fetch_work_item(work_order, params.work_item_id),
         :ok <- check_ask(work_order, item, params) do
      {:ok, [ask_asked(work_order, item, params)]}
    end
  end

  def report_spend(%__MODULE__{} = work_order, %{amount_nano: 0} = params) do
    with {:ok, _item} <- fetch_work_item(work_order, params.work_item_id), do: {:ok, []}
  end

  def report_spend(%__MODULE__{} = work_order, params) do
    with {:ok, item} <- fetch_work_item(work_order, params.work_item_id),
         :ok <- check_spend(work_order, item, params.amount_nano) do
      {:ok,
       check_budget(
         work_order,
         item,
         [work_item_spend_reported(work_order, item, params)],
         params.at
       )}
    end
  end

  def change_budget(%__MODULE__{} = work_order, params) do
    with {:ok, item} <- fetch_work_item(work_order, params.work_item_id),
         :ok <- check_parent_not_paused(work_order, item),
         :ok <- WorkItem.check(item, :change_budget),
         :ok <- check_budget_increase(work_order, item, params.delta_nano),
         :ok <- check_new_budget(item, params.delta_nano) do
      events = [work_item_budget_changed(work_order, item, params)]
      {:ok, check_budget(work_order, item, events, params.at, resume: true)}
    end
  end

  def answer_ask(%__MODULE__{} = work_order, params) do
    with {:ok, ask} <- fetch_ask(work_order, params.ask_id),
         :ok <- check_addressee_not_paused(work_order, ask),
         :ok <- Ask.check(ask, :answer) do
      {:ok, [ask_answered(work_order, ask, params)]}
    end
  end

  defp attachments(params), do: Map.get(params, :attachments, [])

  defp fetch_work_item(work_order, id) do
    case Map.fetch(work_order.work_items, id) do
      {:ok, item} -> {:ok, item}
      :error -> {:error, {:not_found, "Work Item #{id} is not in this Work Order"}}
    end
  end

  defp fetch_ask(work_order, id) do
    case Map.fetch(work_order.asks, id) do
      {:ok, ask} -> {:ok, ask}
      :error -> {:error, {:not_found, "Ask #{id} is not in this Work Order"}}
    end
  end

  defp work_parts(work_order, work_item_id), do: Map.get(work_order.work_parts, work_item_id, [])

  defp upsert_each_part(work_order, item, params) do
    Enum.reduce_while(params.parts, {:ok, []}, fn given, {:ok, events} ->
      parts = work_order |> apply_events(events) |> work_parts(item.id)

      case upsert_part(work_order, item, parts, given, params.at) do
        {:ok, new_events} -> {:cont, {:ok, events ++ new_events}}
        error -> {:halt, error}
      end
    end)
  end

  defp upsert_part(work_order, item, parts, given, at) do
    case Enum.find(parts, &(&1.key == given.key)) do
      nil -> create_part(work_order, item, length(parts), given, at)
      part -> {:ok, update_part(work_order, item, part, given, at)}
    end
  end

  defp create_part(work_order, item, position, %{title: _title} = given, at) do
    created = work_part_created(work_order, item, position, given, at)
    part = WorkPart.apply_event(%WorkPart{}, created)
    {:ok, [created | update_part(work_order, item, part, given, at)]}
  end

  defp create_part(_work_order, _item, _position, given, _at),
    do: {:error, {:rule, "Work Part #{given.key} is new, so it needs a title."}}

  defp update_part(work_order, item, part, given, at) do
    changes = WorkPart.changes(part, given)
    if changes == %{}, do: [], else: [work_part_updated(work_order, item, part, changes, at)]
  end

  defp check_parent_not_paused(_work_order, %{parent_id: nil}), do: :ok

  defp check_parent_not_paused(work_order, item),
    do: WorkItem.check_not_paused(work_order.work_items[item.parent_id])

  defp check_addressee_not_paused(_work_order, %{asked_to_work_item_id: nil}), do: :ok

  defp check_addressee_not_paused(work_order, ask),
    do: WorkItem.check_not_paused(work_order.work_items[ask.asked_to_work_item_id])

  defp check_ask(work_order, item, params) do
    with :ok <- check_supplier_not_paused(work_order, item, params.ask_to),
         :ok <- WorkItem.check(item, {:ask, params.ask_to}) do
      check_regarding(work_order, item, params)
    end
  end

  defp check_supplier_not_paused(work_order, item, :supplier),
    do: check_parent_not_paused(work_order, item)

  defp check_supplier_not_paused(_work_order, _item, :customer), do: :ok

  defp check_regarding(_work_order, _item, %{regarding_id: nil}), do: :ok

  defp check_regarding(work_order, %{id: item_id}, %{ask_to: :customer, regarding_id: id}) do
    case work_order.asks[id] do
      %Ask{state: :open, asked_to_work_item_id: ^item_id} -> :ok
      _ -> regarding_refused()
    end
  end

  defp check_regarding(_work_order, _item, _params), do: regarding_refused()

  defp regarding_refused do
    {:error,
     {:rule, "regarding_id must refer to an open Ask addressed to you when asking your customer"}}
  end

  defp close_asks(work_order, item, reason) do
    for id <- item.ask_ids,
        ask = Map.fetch!(work_order.asks, id),
        ask.state == :open,
        do: ask_closed(work_order, ask, reason)
  end

  defp accept_or_cancel(work_order, %{state: :in_review} = item, accepted_with, params) do
    [
      work_item_accepted(work_order, item, accepted_with, params)
      | close_asks(work_order, item, :accepted)
    ]
  end

  defp accept_or_cancel(work_order, item, accepted_with, params) do
    params =
      Map.merge(params, %{reason_text_id: nil, cancelled_by_user_id: params.accepted_by_user_id})

    [
      work_item_cancelled(work_order, item, accepted_with, params)
      | close_asks(work_order, item, :cancelled)
    ]
  end

  defp check_rounds(item, rounds) when item.push_back_count < rounds, do: :ok

  defp check_rounds(item, rounds) do
    {:error,
     {:rule,
      "You have used all #{rounds} rounds of push back on Work Item #{item.id}. Disagree and commit with commit_work_item."}}
  end

  defp children(work_order, parent), do: Enum.map(parent.child_ids, &work_order.work_items[&1])

  defp open_subtree(work_order, item) do
    descendants = Enum.flat_map(children(work_order, item), &open_subtree(work_order, &1))
    if WorkItem.ended?(item), do: descendants, else: [item | descendants]
  end

  defp lineage(_work_order, nil), do: []

  defp lineage(work_order, id) do
    item = Map.fetch!(work_order.work_items, id)
    [item | lineage(work_order, item.parent_id)]
  end

  defp check_unallocated(work_order, parent, amount, field) do
    held =
      work_order
      |> children(parent)
      |> Enum.reject(&WorkItem.ended?/1)
      |> Enum.map(&max(0, &1.budget_nano - &1.spent_nano))
      |> Enum.sum()

    unallocated = parent.budget_nano - parent.spent_nano - held

    if amount <= unallocated do
      :ok
    else
      {:error,
       {:rule,
        "#{field} of #{Money.format(amount)} is more than your unallocated budget of " <>
          "#{Money.format(unallocated)} (budget #{Money.format(parent.budget_nano)}, " <>
          "spent #{Money.format(parent.spent_nano)}, " <>
          "held by your open items #{Money.format(held)})"}}
    end
  end

  defp check_budget_increase(work_order, %{parent_id: parent_id}, delta)
       when not is_nil(parent_id) and delta > 0,
       do: check_unallocated(work_order, work_order.work_items[parent_id], delta, "amount")

  defp check_budget_increase(_work_order, _item, _delta), do: :ok

  defp check_new_budget(item, delta) do
    if (item.budget_nano + delta) in 1..Input.max_bigint(),
      do: :ok,
      else: {:error, {:rule, "delta_nano must change the budget to a positive 64-bit value"}}
  end

  defp check_spend(work_order, item, amount) do
    max = Input.max_bigint()

    if item.own_spend_nano + amount <= max and
         Enum.all?(lineage(work_order, item.id), &(&1.spent_nano + amount <= max)),
       do: :ok,
       else:
         {:error, {:rule, "amount_nano would exceed 64-bit spend for this item or an ancestor"}}
  end

  defp check_budget(work_order, item, events, at, opts \\ []) do
    after_events = apply_events(work_order, events)
    [target | ancestors] = lineage(after_events, item.id)

    budget_events =
      Enum.flat_map(
        [{target, opts[:resume] == true} | Enum.map(ancestors, &{&1, false})],
        fn {item, resume?} ->
          case WorkItem.budget_change(item, resume?) do
            :paused -> [work_item_paused(work_order, item, at)]
            :resumed -> [work_item_resumed(work_order, item, at)]
            nil -> []
          end
        end
      )

    events ++ budget_events
  end

  defp work_order_created(work_order, params) do
    %WorkOrderCreated{
      work_order_id: work_order.id,
      floor_id: params.floor_id,
      revision_id: params.revision_id,
      customer_id: params.customer_id,
      due_on: params.due_on
    }
  end

  defp work_order_submitted(work_order, params) do
    %WorkOrderSubmitted{
      work_order_id: work_order.id,
      root_work_item_id: params.root_work_item_id,
      submitted_by_user_id: params.submitted_by_user_id
    }
  end

  defp work_item_created(work_order, item, params) do
    %WorkItemCreated{
      work_item_id: item.id,
      work_order_id: work_order.id,
      parent_id: item.parent_id,
      station_id: params.station_id,
      customer_station_id: item.customer_station_id,
      created_by_user_id: params[:submitted_by_user_id],
      title: params.title,
      request_text_id: params.request_text_id,
      acceptance_text_id: params.acceptance_text_id,
      budget_nano: params.budget_nano,
      state: :in_handoff,
      created_at: params.at,
      attachments: attachments(params)
    }
  end

  defp work_item_committed(work_order, item, params) do
    %WorkItemCommitted{
      work_item_id: item.id,
      work_order_id: work_order.id,
      understanding_text_id: params.understanding_text_id,
      committed_by_station_id: item.station_id,
      state: :in_work,
      committed_at: params.at
    }
  end

  defp work_item_pushed_back(work_order, item, params) do
    %WorkItemPushedBack{
      work_item_id: item.id,
      work_order_id: work_order.id,
      reasons_text_id: params.reasons_text_id,
      round: item.push_back_count + 1,
      rounds: params.handoff_rounds,
      pushed_back_by_station_id: item.station_id,
      state: :pushed_back,
      pushed_back_at: params.at
    }
  end

  defp work_item_amended(work_order, item, params) do
    edits = WorkItem.amend(item, params).changes

    %WorkItemAmended{
      work_item_id: item.id,
      work_order_id: work_order.id,
      reply_text_id: params.reply_text_id,
      title: edits[:title],
      request_text_id: edits[:request_text_id],
      acceptance_text_id: edits[:acceptance_text_id],
      rounds_reset: item.state != :pushed_back,
      amended_by_user_id: params.amended_by_user_id,
      amended_by_station_id: customer_station(item, params.amended_by_user_id),
      state: :in_handoff,
      amended_at: params.at
    }
  end

  defp work_item_returned(work_order, item, params) do
    %WorkItemReturned{
      work_item_id: item.id,
      work_order_id: work_order.id,
      result_text_id: params.result_text_id,
      attempt: item.attempt,
      returned_by_station_id: item.station_id,
      state: :in_review,
      returned_at: params.at,
      attachments: attachments(params),
      bundles: Map.get(params, :bundles, [])
    }
  end

  defp work_item_accepted(work_order, item, accepted_with, params) do
    %WorkItemAccepted{
      work_item_id: item.id,
      work_order_id: work_order.id,
      attempt: item.attempt,
      accepted_by_user_id: params.accepted_by_user_id,
      accepted_by_station_id: customer_station(accepted_with, params.accepted_by_user_id),
      state: :accepted,
      accepted_at: params.at
    }
  end

  defp work_item_rejected(work_order, item, params) do
    %WorkItemRejected{
      work_item_id: item.id,
      work_order_id: work_order.id,
      reason_text_id: params.reason_text_id,
      attempt: item.attempt,
      rejected_by_user_id: params.rejected_by_user_id,
      rejected_by_station_id: customer_station(item, params.rejected_by_user_id),
      state: :in_work,
      rejected_at: params.at
    }
  end

  defp work_item_cancelled(work_order, item, cancelled_with, params) do
    %WorkItemCancelled{
      work_item_id: item.id,
      work_order_id: work_order.id,
      cancelled_with: params.work_item_id,
      reason_text_id: params.reason_text_id,
      cancelled_by_user_id: params.cancelled_by_user_id,
      cancelled_by_station_id: customer_station(cancelled_with, params.cancelled_by_user_id),
      state: :cancelled,
      cancelled_at: params.at
    }
  end

  defp work_item_spend_reported(work_order, item, params) do
    %WorkItemSpendReported{
      work_item_id: item.id,
      work_order_id: work_order.id,
      amount_nano: params.amount_nano,
      input_tokens: params.input_tokens,
      output_tokens: params.output_tokens,
      cache_read_tokens: params.cache_read_tokens,
      cache_write_tokens: params.cache_write_tokens,
      model: params.model,
      estimate: params.estimate
    }
  end

  defp work_item_budget_changed(work_order, item, params) do
    %WorkItemBudgetChanged{
      work_item_id: item.id,
      work_order_id: work_order.id,
      delta_nano: params.delta_nano,
      old_nano: item.budget_nano,
      new_nano: item.budget_nano + params.delta_nano,
      changed_by_user_id: params.changed_by_user_id,
      changed_by_station_id: customer_station(item, params.changed_by_user_id)
    }
  end

  defp blocker_raised(work_order, item, params) do
    %BlockerRaised{
      blocker_id: params.blocker_id,
      work_item_id: item.id,
      work_order_id: work_order.id,
      reason: params.reason,
      detail: params.detail,
      raised_by: params.raised_by,
      raised_by_station_id: item.station_id,
      raised_at: params.raised_at
    }
  end

  defp blocker_cleared(work_order, params) do
    {:ok, item} = fetch_work_item(work_order, params.work_item_id)

    %BlockerCleared{
      blocker_id: params.blocker_id,
      work_item_id: params.work_item_id,
      work_order_id: work_order.id,
      cleared_by_user_id: params.cleared_by_user_id,
      cleared_by_station_id: clearing_station(item, params),
      cleared_by: params.cleared_by,
      cleared_at: params.cleared_at,
      reason_text_id: params.reason_text_id
    }
  end

  defp work_part_created(work_order, item, position, given, at) do
    %WorkPartCreated{
      work_item_id: item.id,
      work_order_id: work_order.id,
      key: given.key,
      title: given.title,
      depends_on: Map.get(given, :depends_on, []),
      position: position,
      created_at: at
    }
  end

  defp work_part_updated(work_order, item, part, changes, at) do
    struct!(
      %WorkPartUpdated{
        work_item_id: item.id,
        work_order_id: work_order.id,
        key: part.key,
        updated_at: at
      },
      changes
    )
  end

  defp customer_station(item, nil), do: item.customer_station_id
  defp customer_station(_item, _user_id), do: nil

  defp clearing_station(_item, %{cleared_by: nil}), do: nil
  defp clearing_station(_item, %{cleared_by_user_id: user_id}) when not is_nil(user_id), do: nil
  defp clearing_station(%{worker: worker} = item, %{cleared_by: worker}), do: item.station_id
  defp clearing_station(item, _params), do: item.customer_station_id

  defp work_item_worker_assigned(work_order, item, params) do
    %WorkItemWorkerAssigned{
      work_item_id: item.id,
      work_order_id: work_order.id,
      worker: params.worker
    }
  end

  defp work_item_paused(work_order, item, at) do
    %WorkItemPaused{
      work_item_id: item.id,
      work_order_id: work_order.id,
      spent_nano: item.spent_nano,
      budget_nano: item.budget_nano,
      state: :paused,
      paused_at: at
    }
  end

  defp work_item_resumed(work_order, item, at) do
    %WorkItemResumed{
      work_item_id: item.id,
      work_order_id: work_order.id,
      spent_nano: item.spent_nano,
      budget_nano: item.budget_nano,
      state: :in_work,
      resumed_at: at
    }
  end

  defp ask_asked(work_order, item, params) do
    {asking_work_item_id, asking_station_id} = asker(item, params.ask_to)

    {asked_to_kind, asked_to_id, asked_to_work_item_id} =
      recipient(work_order, item, params.ask_to)

    %AskAsked{
      ask_id: params.ask_id,
      work_order_id: work_order.id,
      work_item_id: item.id,
      asking_work_item_id: asking_work_item_id,
      asking_station_id: asking_station_id,
      asked_to_kind: asked_to_kind,
      asked_to_id: asked_to_id,
      asked_to_work_item_id: asked_to_work_item_id,
      text_id: params.text_id,
      wait: params.wait,
      regarding_id: params.regarding_id,
      asked_at: params.asked_at
    }
  end

  defp asker(item, :customer), do: {item.id, item.station_id}
  defp asker(item, :supplier), do: {item.parent_id, item.customer_station_id}

  defp recipient(work_order, %{customer_station_id: nil}, :customer),
    do: {:user, work_order.submitted_by_user_id, nil}

  defp recipient(_work_order, item, :customer),
    do: {:station, item.customer_station_id, item.parent_id}

  defp recipient(_work_order, item, :supplier), do: {:station, item.station_id, item.id}

  defp ask_answered(work_order, ask, params) do
    %AskAnswered{
      ask_id: ask.id,
      work_order_id: work_order.id,
      work_item_id: ask.work_item_id,
      answer_text_id: params.answer_text_id,
      answered_by_user_id: params.answered_by_user_id,
      answered_by_station_id: if(ask.asked_to_kind == :station, do: ask.asked_to_id),
      answered_at: params.answered_at
    }
  end

  defp ask_closed(work_order, ask, reason) do
    %AskClosed{
      ask_id: ask.id,
      work_order_id: work_order.id,
      work_item_id: ask.work_item_id,
      reason: reason
    }
  end

  defp apply_events(work_order, events), do: Enum.reduce(events, work_order, &apply_event(&2, &1))

  def apply_event(%__MODULE__{} = work_order, :retired), do: work_order

  def apply_event(%__MODULE__{} = work_order, %WorkOrderCreated{} = event) do
    %{
      work_order
      | id: event.work_order_id,
        floor_id: event.floor_id,
        revision_id: event.revision_id,
        customer_id: event.customer_id,
        due_on: event.due_on,
        status: :created
    }
  end

  def apply_event(%__MODULE__{} = work_order, %WorkOrderSubmitted{} = event) do
    %{
      work_order
      | root_work_item_id: event.root_work_item_id,
        submitted_by_user_id: event.submitted_by_user_id,
        status: :submitted
    }
  end

  def apply_event(%__MODULE__{} = work_order, %WorkItemCreated{} = event) do
    item = WorkItem.apply_event(%WorkItem{}, event)
    work_order = put_in(work_order.work_items[event.work_item_id], item)
    add_child(work_order, event.parent_id, event.work_item_id)
  end

  def apply_event(%__MODULE__{} = work_order, %event_type{} = event)
      when event_type in @work_item_changes,
      do: update_in(work_order.work_items[event.work_item_id], &WorkItem.apply_event(&1, event))

  def apply_event(%__MODULE__{} = work_order, %WorkItemSpendReported{} = event) do
    item = Map.fetch!(work_order.work_items, event.work_item_id)
    work_order = put_in(work_order.work_items[item.id], WorkItem.apply_event(item, event))

    work_order
    |> lineage(item.parent_id)
    |> Enum.reduce(work_order, fn ancestor, work_order ->
      put_in(work_order.work_items[ancestor.id], WorkItem.add_spend(ancestor, event.amount_nano))
    end)
  end

  def apply_event(%__MODULE__{} = work_order, %AskAsked{} = event) do
    work_order = put_in(work_order.asks[event.ask_id], Ask.apply_event(%Ask{}, event))
    update_in(work_order.work_items[event.work_item_id], &WorkItem.add_ask(&1, event.ask_id))
  end

  def apply_event(%__MODULE__{} = work_order, %event_type{} = event)
      when event_type in [AskAnswered, AskClosed],
      do: update_in(work_order.asks[event.ask_id], &Ask.apply_event(&1, event))

  def apply_event(%__MODULE__{} = work_order, %BlockerRaised{} = event),
    do:
      put_in(work_order.blockers[event.blocker_id], %{
        work_item_id: event.work_item_id,
        open?: true
      })

  def apply_event(%__MODULE__{} = work_order, %BlockerCleared{} = event),
    do: put_in(work_order.blockers[event.blocker_id].open?, false)

  def apply_event(%__MODULE__{} = work_order, %WorkPartCreated{work_item_id: id} = event) do
    part = WorkPart.apply_event(%WorkPart{}, event)
    put_in(work_order.work_parts[id], work_parts(work_order, id) ++ [part])
  end

  def apply_event(
        %__MODULE__{} = work_order,
        %WorkPartUpdated{work_item_id: id, key: key} = event
      ) do
    update_in(work_order.work_parts[id], fn parts ->
      Enum.map(parts, &if(&1.key == key, do: WorkPart.apply_event(&1, event), else: &1))
    end)
  end

  defp add_child(work_order, nil, _child_id), do: work_order

  defp add_child(work_order, parent_id, child_id),
    do: update_in(work_order.work_items[parent_id], &WorkItem.add_child(&1, child_id))
end
