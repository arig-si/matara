defmodule Matara.Work.WorkOrder do
  @moduledoc false

  alias Matara.Work.Events.{
    WorkItemAccepted,
    WorkItemAmended,
    WorkItemCancelled,
    WorkItemCommitted,
    WorkItemCreated,
    WorkItemPushedBack,
    WorkItemRejected,
    WorkItemReturned,
    WorkOrderCreated,
    WorkOrderSubmitted
  }

  alias Matara.Money
  alias Matara.Work.WorkOrder.WorkItem

  @work_item_changes [
    WorkItemAccepted,
    WorkItemAmended,
    WorkItemCancelled,
    WorkItemCommitted,
    WorkItemPushedBack,
    WorkItemRejected,
    WorkItemReturned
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
    work_items: %{}
  ]

  def submit_work_order(%__MODULE__{status: :new}, params, _opts) do
    work_item_params =
      params
      |> Map.drop([:root_work_item_id])
      |> Map.put(:work_item_id, params.root_work_item_id)

    {:ok,
     [
       work_order_created(params),
       work_order_submitted(params),
       work_item_created(work_item_params)
     ]}
  end

  def submit_work_order(%__MODULE__{}, _params, _opts),
    do: {:error, {:conflict, "the Work Order is not new"}}

  def commit_work_item(%__MODULE__{} = work_order, params, opts) do
    with {:ok, item} <- fetch_work_item(work_order, params.work_item_id),
         :ok <- WorkItem.check(item, :commit, opts[:actor]) do
      {:ok, [work_item_committed(work_order, item, params)]}
    end
  end

  def push_back_work_item(%__MODULE__{} = work_order, params, opts) do
    with {:ok, item} <- fetch_work_item(work_order, params.work_item_id),
         :ok <- WorkItem.check(item, :push_back, opts[:actor]),
         :ok <- check_rounds(item, params.handoff_rounds) do
      {:ok, [work_item_pushed_back(work_order, item, params)]}
    end
  end

  def amend_work_item(%__MODULE__{} = work_order, params, opts) do
    with {:ok, item} <- fetch_work_item(work_order, params.work_item_id),
         :ok <- WorkItem.check(item, :amend, opts[:actor]) do
      {:ok, [work_item_amended(work_order, item, params, opts[:actor])]}
    end
  end

  def return_work_item(%__MODULE__{} = work_order, params, opts) do
    with {:ok, item} <- fetch_work_item(work_order, params.work_item_id),
         :ok <- WorkItem.check(item, :return, opts[:actor]) do
      {:ok, [work_item_returned(work_order, item, params)]}
    end
  end

  def accept_work_item(%__MODULE__{} = work_order, params, opts) do
    with {:ok, item} <- fetch_work_item(work_order, params.work_item_id),
         :ok <- WorkItem.check(item, :accept, opts[:actor]) do
      {:ok, [work_item_accepted(work_order, item, opts[:actor])]}
    end
  end

  def reject_work_item(%__MODULE__{} = work_order, params, opts) do
    with {:ok, item} <- fetch_work_item(work_order, params.work_item_id),
         :ok <- WorkItem.check(item, :reject, opts[:actor]) do
      {:ok, [work_item_rejected(work_order, item, params, opts[:actor])]}
    end
  end

  def create_child_work_item(%__MODULE__{} = work_order, params, opts) do
    with {:ok, parent} <- fetch_work_item(work_order, params.work_item_id),
         :ok <- WorkItem.check(parent, :create_child, opts[:actor]),
         :ok <- check_unallocated(work_order, parent, params.budget_nano) do
      {:ok, [work_item_created(child_params(work_order, parent, params))]}
    end
  end

  def cancel_work_item(%__MODULE__{} = work_order, params, opts) do
    with {:ok, item} <- fetch_work_item(work_order, params.work_item_id),
         :ok <- WorkItem.check(item, :cancel, opts[:actor]) do
      {:ok,
       for cancelled <- open_subtree(work_order, item) do
         work_item_cancelled(work_order, cancelled, item, params, opts[:actor])
       end}
    end
  end

  defp fetch_work_item(work_order, id) do
    case Map.fetch(work_order.work_items, id) do
      {:ok, item} -> {:ok, item}
      :error -> {:error, {:not_found, "Work Item #{id} is not in this Work Order"}}
    end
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
    if WorkItem.final?(item), do: descendants, else: [item | descendants]
  end

  defp check_unallocated(work_order, parent, budget) do
    held =
      work_order
      |> children(parent)
      |> Enum.reject(&WorkItem.final?/1)
      |> Enum.map(& &1.budget_nano)
      |> Enum.sum()

    unallocated = parent.budget_nano - held

    if budget <= unallocated do
      :ok
    else
      {:error,
       {:rule,
        "budget of #{Money.format(budget)} is more than your unallocated budget of " <>
          "#{Money.format(unallocated)} (budget #{Money.format(parent.budget_nano)}, " <>
          "held by your open items #{Money.format(held)})"}}
    end
  end

  defp child_params(work_order, parent, params) do
    params
    |> Map.take([:station_id, :title, :request, :acceptance, :profile, :budget_nano])
    |> Map.merge(%{
      work_item_id: params.child_work_item_id,
      work_order_id: work_order.id,
      parent_id: parent.id,
      customer_station_id: parent.station_id
    })
  end

  defp work_order_created(params) do
    %WorkOrderCreated{
      work_order_id: params.work_order_id,
      floor_id: params.floor_id,
      revision_id: params.revision_id,
      customer_id: params.customer_id,
      due_on: params.due_on
    }
  end

  defp work_order_submitted(params) do
    %WorkOrderSubmitted{
      work_order_id: params.work_order_id,
      root_work_item_id: params.root_work_item_id,
      submitted_by_user_id: params.submitted_by_user_id
    }
  end

  defp work_item_created(params) do
    %WorkItemCreated{
      work_item_id: params.work_item_id,
      work_order_id: params.work_order_id,
      parent_id: params[:parent_id],
      station_id: params.station_id,
      customer_station_id: params[:customer_station_id],
      title: params.title,
      request: params.request,
      acceptance: params.acceptance,
      profile: params.profile,
      budget_nano: params.budget_nano
    }
  end

  defp work_item_committed(work_order, item, params) do
    %WorkItemCommitted{
      work_item_id: item.id,
      work_order_id: work_order.id,
      understanding: params.understanding
    }
  end

  defp work_item_pushed_back(work_order, item, params) do
    %WorkItemPushedBack{
      work_item_id: item.id,
      work_order_id: work_order.id,
      reasons: params.reasons,
      round: item.push_back_count + 1,
      rounds: params.handoff_rounds
    }
  end

  defp work_item_amended(work_order, item, params, actor) do
    edits = WorkItem.amend(item, params).changes

    %WorkItemAmended{
      work_item_id: item.id,
      work_order_id: work_order.id,
      reply: params.reply,
      title: edits[:title],
      request: edits[:request],
      acceptance: edits[:acceptance],
      rounds_reset: item.state != :pushed_back,
      amended_by_user_id: WorkItem.customer_user_id(actor)
    }
  end

  defp work_item_returned(work_order, item, params) do
    %WorkItemReturned{
      work_item_id: item.id,
      work_order_id: work_order.id,
      result: params.result,
      attempt: item.attempt
    }
  end

  defp work_item_accepted(work_order, item, actor) do
    %WorkItemAccepted{
      work_item_id: item.id,
      work_order_id: work_order.id,
      attempt: item.attempt,
      accepted_by_user_id: WorkItem.customer_user_id(actor)
    }
  end

  defp work_item_rejected(work_order, item, params, actor) do
    %WorkItemRejected{
      work_item_id: item.id,
      work_order_id: work_order.id,
      reason: params.reason,
      attempt: item.attempt,
      rejected_by_user_id: WorkItem.customer_user_id(actor)
    }
  end

  defp work_item_cancelled(work_order, item, cancelled_with, params, actor) do
    %WorkItemCancelled{
      work_item_id: item.id,
      work_order_id: work_order.id,
      cancelled_with: cancelled_with.id,
      reason: params.reason,
      cancelled_by_user_id: WorkItem.customer_user_id(actor)
    }
  end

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

  defp add_child(work_order, nil, _child_id), do: work_order

  defp add_child(work_order, parent_id, child_id),
    do: update_in(work_order.work_items[parent_id], &WorkItem.add_child(&1, child_id))
end
