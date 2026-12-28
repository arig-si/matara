defmodule Matara.Work.WorkOrder.WorkItem do
  @moduledoc false

  use Ecto.Schema

  import Ecto.Changeset

  alias Matara.Ids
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
  alias Matara.Work.WorkerState
  alias Matara.Work.WorkItemState

  @primary_key false
  embedded_schema do
    field :id, TypeID, prefix: Ids.work_item_prefix()
    field :work_order_id, TypeID, prefix: Ids.work_order_prefix()
    field :parent_id, TypeID, prefix: Ids.work_item_prefix()
    field :station_id, Ecto.UUID
    field :customer_station_id, Ecto.UUID
    field :title, :string
    field :request_text_id, Ecto.UUID
    field :acceptance_text_id, Ecto.UUID
    field :worker, :string
    field :worker_reference, :string
    field :worker_state, Ecto.Enum, values: WorkerState.values(), default: :waiting
    field :budget_nano, :integer
    field :own_spend_nano, :integer, default: 0
    field :spent_nano, :integer, default: 0
    field :returned_attempt, :integer
    field :file_sha256s, {:array, :string}, default: []

    field :state, Ecto.Enum, values: WorkItemState.values()

    field :attempt, :integer, default: 1
    field :push_back_count, :integer, default: 0
    field :child_ids, {:array, TypeID}, prefix: Ids.work_item_prefix(), default: []
    field :ask_ids, {:array, TypeID}, prefix: Ids.ask_prefix(), default: []
  end

  @editable [:title, :request_text_id, :acceptance_text_id]

  def apply_event(%__MODULE__{} = item, %WorkItemCreated{} = event) do
    update(item,
      id: event.work_item_id,
      work_order_id: event.work_order_id,
      parent_id: event.parent_id,
      station_id: event.station_id,
      customer_station_id: event.customer_station_id,
      title: event.title,
      request_text_id: event.request_text_id,
      acceptance_text_id: event.acceptance_text_id,
      budget_nano: event.budget_nano,
      state: event.state,
      file_sha256s: file_sha256s(event.attachments)
    )
  end

  def apply_event(%__MODULE__{} = item, %WorkItemCommitted{} = event),
    do: update(item, state: event.state)

  def apply_event(%__MODULE__{} = item, %WorkItemPushedBack{} = event),
    do: update(item, state: event.state, push_back_count: event.round)

  def apply_event(%__MODULE__{} = item, %WorkItemAmended{} = event) do
    item
    |> amend(event)
    |> change(state: event.state)
    |> reset_rounds(event.rounds_reset)
    |> apply_changes()
  end

  def apply_event(%__MODULE__{} = item, %WorkItemReturned{} = event) do
    update(item,
      state: event.state,
      returned_attempt: event.attempt,
      file_sha256s:
        Enum.uniq(item.file_sha256s ++ file_sha256s(event.attachments ++ event.bundles))
    )
  end

  def apply_event(%__MODULE__{} = item, %WorkItemAccepted{} = event),
    do: update(item, state: event.state, worker_state: nil)

  def apply_event(%__MODULE__{} = item, %WorkItemRejected{} = event),
    do: update(item, state: event.state, attempt: event.attempt + 1)

  def apply_event(%__MODULE__{} = item, %WorkItemCancelled{} = event),
    do: update(item, state: event.state, worker_state: nil)

  def apply_event(%__MODULE__{} = item, %WorkItemSpendReported{} = event) do
    item
    |> add_spend(event.amount_nano)
    |> update(own_spend_nano: item.own_spend_nano + event.amount_nano)
  end

  def apply_event(%__MODULE__{} = item, %WorkItemBudgetChanged{} = event),
    do: update(item, budget_nano: event.new_nano)

  def apply_event(%__MODULE__{} = item, %WorkItemPaused{} = event),
    do: update(item, state: event.state)

  def apply_event(%__MODULE__{} = item, %WorkItemResumed{} = event),
    do: update(item, state: event.state)

  def apply_event(%__MODULE__{} = item, %WorkItemWorkerAssigned{} = event) do
    update(item,
      worker: event.worker,
      worker_reference: event.worker_reference,
      worker_state: :assigned
    )
  end

  def apply_event(%__MODULE__{} = item, %WorkItemWorkerStarted{}),
    do: update(item, worker_state: :working)

  def apply_event(%__MODULE__{} = item, %WorkItemWorkerGone{}),
    do: update(item, worker: nil, worker_reference: nil, worker_state: :waiting)

  def add_spend(%__MODULE__{} = item, amount),
    do: update(item, spent_nano: item.spent_nano + amount)

  def add_child(%__MODULE__{} = item, child_id),
    do: update(item, child_ids: item.child_ids ++ [child_id])

  def add_ask(%__MODULE__{} = item, ask_id), do: update(item, ask_ids: item.ask_ids ++ [ask_id])

  def amend(item, params) do
    given =
      for field <- @editable,
          value = Map.get(params, field),
          not is_nil(value),
          into: %{},
          do: {field, value}

    cast(item, given, @editable, empty_values: [])
  end

  defp file_sha256s(attachments),
    do: for(%{file_sha256: digest} <- attachments, digest, uniq: true, do: digest)

  defp update(item, changes), do: item |> change(changes) |> apply_changes()

  defp reset_rounds(changeset, true), do: change(changeset, push_back_count: 0)
  defp reset_rounds(changeset, false), do: changeset

  @ended_states WorkItemState.ended()
  @open_states [:in_handoff, :pushed_back, :in_work, :paused, :in_review]
  @verbs %{commit: "commit", push_back: "push back", accept: "accept", reject: "reject"}

  def ended?(item), do: item.state in @ended_states

  def worked_by?(item, reference),
    do: item.worker_state in [:assigned, :working] and item.worker_reference == reference

  def budget_change(%{state: :in_work} = item, _resume?) when item.spent_nano >= item.budget_nano,
    do: :paused

  def budget_change(%{state: :paused} = item, true) when item.spent_nano < item.budget_nano,
    do: :resumed

  def budget_change(_item, _resume?), do: nil

  def check_not_paused(%{state: :paused} = item) do
    rule(
      "Work Item #{item.id} is paused because its budget ran out. Its customer must raise its budget above its current spend before you can make changes."
    )
  end

  def check_not_paused(_item), do: :ok

  def check(%{state: :pushed_back} = item, action) when action in [:commit, :push_back] do
    rule("Your push back on Work Item #{item.id} is still waiting for your customer's reply.")
  end

  def check(%{state: state} = item, action)
      when action in [:commit, :push_back] and state != :in_handoff do
    rule(
      "You can only #{@verbs[action]} on Work Item #{item.id} during handoff, and it is currently #{state}."
    )
  end

  def check(%{state: :in_handoff} = item, :amend) do
    rule("Work Item #{item.id} is in handoff and has no push back waiting for your reply.")
  end

  def check(%{state: :in_review} = item, :amend) do
    rule("Work Item #{item.id} has returned its result, which waits to be accepted or rejected.")
  end

  def check(%{state: state} = item, :amend) when state in @ended_states,
    do: rule("Work Item #{item.id} can no longer be amended because it is #{state}.")

  def check(%{state: state} = item, :cancel) when state in @ended_states,
    do: rule("Work Item #{item.id} can no longer be cancelled because it is #{state}.")

  def check(item, {:ask, :customer}),
    do: require_state(item, "ask", [:in_handoff, :pushed_back, :in_work, :in_review])

  def check(item, {:ask, :supplier}),
    do: require_state(item, "ask", [:in_handoff, :pushed_back, :in_work, :paused, :in_review])

  def check(item, :create_child),
    do: require_state(item, "create a Work Item from it", [:in_handoff, :pushed_back, :in_work])

  def check(item, action) when action in [:accept, :reject],
    do: require_state(item, action, [:in_review])

  def check(%{state: state} = item, :change_budget) when state in @ended_states,
    do: require_state(item, "change its budget", @open_states)

  def check(item, :return), do: require_state(item, "return its result", [:in_work])
  def check(item, :assign_worker), do: require_state(item, "assign a Worker", @open_states)
  def check(item, :raise_blocker), do: require_state(item, "raise a Blocker", @open_states)
  def check(_item, _action), do: :ok

  def check_attachments(item, attachments) do
    attachments
    |> Enum.with_index()
    |> Enum.find_value(:ok, fn {attachment, index} ->
      if attachment.file_sha256 && attachment.file_sha256 not in item.file_sha256s,
        do:
          rule(
            "attachments[#{index}].file_sha256 must be the SHA-256 digest of a File you can attach. " <>
              "You can attach the Files attached to Work Item #{item.id} and the Files it returned."
          )
    end)
  end

  defp require_state(item, action, allowed) do
    if item.state in allowed do
      :ok
    else
      action = if is_atom(action), do: @verbs[action], else: action
      states = Enum.join(allowed, " or ")
      rule("Work Item #{item.id} is #{item.state}. You can only #{action} while it is #{states}.")
    end
  end

  defp rule(message), do: {:error, {:rule, message}}
end
