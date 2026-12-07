defmodule Matara.Work.WorkOrder do
  @moduledoc false

  alias Matara.Work.Events.{
    WorkItemAccepted,
    WorkItemAmended,
    WorkItemCommitted,
    WorkItemCreated,
    WorkItemPushedBack,
    WorkItemRejected,
    WorkItemReturned,
    WorkOrderCreated,
    WorkOrderSubmitted
  }

  alias Matara.Work.WorkOrder.WorkItem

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
      station_id: params.station_id,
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
    edits =
      params
      |> Map.take([:title, :request, :acceptance])
      |> Map.reject(fn {field, value} -> is_nil(value) or Map.fetch!(item, field) == value end)

    struct!(
      %WorkItemAmended{
        work_item_id: item.id,
        work_order_id: work_order.id,
        reply: params.reply,
        rounds_reset: item.state != :pushed_back,
        amended_by_user_id: WorkItem.customer_user_id(actor)
      },
      edits
    )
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
    item =
      struct!(
        WorkItem,
        event
        |> Map.take([
          :work_order_id,
          :station_id,
          :title,
          :request,
          :acceptance,
          :profile,
          :budget_nano
        ])
        |> Map.put(:id, event.work_item_id)
      )

    put_in(work_order.work_items[event.work_item_id], item)
  end

  def apply_event(%__MODULE__{} = work_order, %WorkItemCommitted{} = event),
    do: update_item(work_order, event, &%{&1 | state: :in_work, commitment: event.understanding})

  def apply_event(%__MODULE__{} = work_order, %WorkItemPushedBack{} = event),
    do: update_item(work_order, event, &%{&1 | state: :pushed_back, push_back_count: event.round})

  def apply_event(%__MODULE__{} = work_order, %WorkItemAmended{} = event) do
    update_item(work_order, event, fn item ->
      edits =
        event
        |> Map.take([:title, :request, :acceptance])
        |> Map.reject(fn {_field, value} -> is_nil(value) end)

      item = struct!(item, Map.put(edits, :state, :in_handoff))
      if event.rounds_reset, do: %{item | push_back_count: 0, commitment: nil}, else: item
    end)
  end

  def apply_event(%__MODULE__{} = work_order, %WorkItemReturned{} = event) do
    update_item(
      work_order,
      event,
      &%{&1 | state: :in_review, result: event.result, returned_attempt: event.attempt}
    )
  end

  def apply_event(%__MODULE__{} = work_order, %WorkItemAccepted{} = event),
    do: update_item(work_order, event, &%{&1 | state: :accepted})

  def apply_event(%__MODULE__{} = work_order, %WorkItemRejected{} = event),
    do: update_item(work_order, event, &%{&1 | state: :in_work, attempt: event.attempt + 1})

  defp update_item(work_order, event, fun),
    do: update_in(work_order.work_items[event.work_item_id], fun)
end
