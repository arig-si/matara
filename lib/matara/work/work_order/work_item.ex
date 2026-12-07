defmodule Matara.Work.WorkOrder.WorkItem do
  @moduledoc """
  A Work Item inside the `Matara.Work.WorkOrder` aggregate, with the rules that
  decide in which states an action is allowed.
  """

  use Ecto.Schema

  import Ecto.Changeset

  alias Matara.Work.Events.{
    WorkItemAccepted,
    WorkItemAmended,
    WorkItemBudgetChanged,
    WorkItemCancelled,
    WorkItemCommitted,
    WorkItemCreated,
    WorkItemCursorMoved,
    WorkItemPaused,
    WorkItemPushedBack,
    WorkItemRejected,
    WorkItemResumed,
    WorkItemReturned,
    WorkItemSpendReported
  }

  alias Matara.Work.Ids

  @primary_key false
  embedded_schema do
    field :id, TypeID, prefix: Ids.work_item_prefix()
    field :work_order_id, TypeID, prefix: Ids.work_order_prefix()
    field :parent_id, TypeID, prefix: Ids.work_item_prefix()
    field :station_id, Ecto.UUID
    field :customer_station_id, Ecto.UUID
    field :title, :string
    field :request, :string
    field :acceptance, :string
    field :profile, :string
    field :budget_nano, :integer
    field :own_spend_nano, :integer, default: 0
    field :spent_nano, :integer, default: 0
    field :commitment, :string
    field :result, :string
    field :returned_attempt, :integer
    field :cursor, :integer, default: 0

    field :state, Ecto.Enum,
      values: [:in_handoff, :pushed_back, :in_work, :paused, :in_review, :accepted, :cancelled],
      default: :in_handoff

    field :attempt, :integer, default: 1
    field :push_back_count, :integer, default: 0
    field :child_ids, {:array, TypeID}, prefix: Ids.work_item_prefix(), default: []
    field :ask_ids, {:array, TypeID}, prefix: Ids.ask_prefix(), default: []
  end

  @editable [:title, :request, :acceptance]

  def apply_event(%__MODULE__{} = item, %WorkItemCreated{} = event) do
    update(item,
      id: event.work_item_id,
      work_order_id: event.work_order_id,
      parent_id: event.parent_id,
      station_id: event.station_id,
      customer_station_id: event.customer_station_id,
      title: event.title,
      request: event.request,
      acceptance: event.acceptance,
      profile: event.profile,
      budget_nano: event.budget_nano
    )
  end

  def apply_event(%__MODULE__{} = item, %WorkItemCommitted{} = event),
    do: update(item, state: :in_work, commitment: event.understanding)

  def apply_event(%__MODULE__{} = item, %WorkItemPushedBack{} = event),
    do: update(item, state: :pushed_back, push_back_count: event.round)

  def apply_event(%__MODULE__{} = item, %WorkItemAmended{} = event) do
    item
    |> amend(event)
    |> change(state: :in_handoff)
    |> reset_rounds(event.rounds_reset)
    |> apply_changes()
  end

  def apply_event(%__MODULE__{} = item, %WorkItemReturned{} = event),
    do: update(item, state: :in_review, result: event.result, returned_attempt: event.attempt)

  def apply_event(%__MODULE__{} = item, %WorkItemAccepted{}),
    do: update(item, state: :accepted)

  def apply_event(%__MODULE__{} = item, %WorkItemRejected{} = event),
    do: update(item, state: :in_work, attempt: event.attempt + 1)

  def apply_event(%__MODULE__{} = item, %WorkItemCancelled{}),
    do: update(item, state: :cancelled)

  def apply_event(%__MODULE__{} = item, %WorkItemSpendReported{} = event) do
    item
    |> add_spend(event.amount_nano)
    |> update(own_spend_nano: item.own_spend_nano + event.amount_nano)
  end

  def apply_event(%__MODULE__{} = item, %WorkItemBudgetChanged{} = event),
    do: update(item, budget_nano: event.new_nano)

  def apply_event(%__MODULE__{} = item, %WorkItemPaused{}),
    do: update(item, state: :paused)

  def apply_event(%__MODULE__{} = item, %WorkItemResumed{}),
    do: update(item, state: :in_work)

  def apply_event(%__MODULE__{} = item, %WorkItemCursorMoved{} = event),
    do: update(item, cursor: event.to)

  def add_spend(%__MODULE__{} = item, amount),
    do: update(item, spent_nano: item.spent_nano + amount)

  def add_child(%__MODULE__{} = item, child_id),
    do: update(item, child_ids: item.child_ids ++ [child_id])

  def add_ask(%__MODULE__{} = item, ask_id),
    do: update(item, ask_ids: item.ask_ids ++ [ask_id])

  def amend(item, %{title: title, request: request, acceptance: acceptance}) do
    given =
      for {field, value} <- [title: title, request: request, acceptance: acceptance],
          not is_nil(value),
          into: %{},
          do: {field, value}

    cast(item, given, @editable, empty_values: [])
  end

  defp update(item, changes), do: item |> change(changes) |> apply_changes()

  defp reset_rounds(changeset, true), do: change(changeset, push_back_count: 0, commitment: nil)
  defp reset_rounds(changeset, false), do: changeset

  @final_states [:accepted, :cancelled]
  @open_states [:in_handoff, :pushed_back, :in_work, :paused, :in_review]
  @verbs %{commit: "commit", push_back: "push back", accept: "accept", reject: "reject"}

  def final?(item), do: item.state in @final_states

  def budget_change(%{state: :in_work} = item, _resume?)
      when item.spent_nano >= item.budget_nano,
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
    rule(
      "Your push back on Work Item #{item.id} is still waiting for your customer's reply. End your turn. The reply arrives in your inbox."
    )
  end

  def check(%{state: state} = item, action)
      when action in [:commit, :push_back] and state != :in_handoff do
    rule(
      "You can only #{@verbs[action]} on Work Item #{item.id} during handoff, and it is currently #{state}."
    )
  end

  def check(%{state: :in_handoff} = item, :amend) do
    rule(
      "Work Item #{item.id} is in handoff and has no push back waiting for your reply. Wait for its supplier to commit or push back, or send it an Ask."
    )
  end

  def check(%{state: :in_review} = item, :amend) do
    rule(
      "Work Item #{item.id} has returned its result. Use accept(item_id) or reject(item_id, reason)."
    )
  end

  def check(%{state: state} = item, :amend) when state in @final_states,
    do: rule("Work Item #{item.id} can no longer be amended because it is #{state}.")

  def check(%{state: state} = item, :cancel) when state in @final_states,
    do: rule("Work Item #{item.id} can no longer be cancelled because it is #{state}.")

  def check(item, {:ask, :customer}),
    do: require_state(item, "ask", [:in_handoff, :pushed_back, :in_work, :in_review])

  def check(item, {:ask, :supplier}),
    do: require_state(item, "ask", [:in_handoff, :pushed_back, :in_work, :paused, :in_review])

  def check(item, :create_child),
    do: require_state(item, "create_work_item", [:in_handoff, :pushed_back, :in_work])

  def check(item, action) when action in [:accept, :reject],
    do: require_state(item, action, [:in_review])

  def check(%{state: state} = item, :change_budget) when state in @final_states,
    do: require_state(item, "add_budget", @open_states)

  def check(item, :return), do: require_state(item, "return_result", [:in_work])
  def check(_item, _action), do: :ok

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
