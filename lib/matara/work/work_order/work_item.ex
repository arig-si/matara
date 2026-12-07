defmodule Matara.Work.WorkOrder.WorkItem do
  @moduledoc """
  A Work Item inside the `Matara.Work.WorkOrder` aggregate, with the rules that
  decide who may act on it and in which states.

  Its supplier is the runner of the Work Item itself on its Station. Its
  customer is the runner of its parent Work Item on the customer Station, or,
  for a root Work Item, a member.
  """

  use Ecto.Schema

  import Ecto.Changeset
  import Matara.Access.Scope, only: [is_member: 1]

  alias Matara.Access.Scope

  alias Matara.Work.Events.{
    WorkItemAccepted,
    WorkItemAmended,
    WorkItemCancelled,
    WorkItemCommitted,
    WorkItemCreated,
    WorkItemPushedBack,
    WorkItemRejected,
    WorkItemReturned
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
    field :commitment, :string
    field :result, :string
    field :returned_attempt, :integer

    field :state, Ecto.Enum,
      values: [:in_handoff, :pushed_back, :in_work, :paused, :in_review, :accepted, :cancelled],
      default: :in_handoff

    field :attempt, :integer, default: 1
    field :push_back_count, :integer, default: 0
    field :child_ids, {:array, TypeID}, prefix: Ids.work_item_prefix(), default: []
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

  def add_child(%__MODULE__{} = item, child_id),
    do: update(item, child_ids: item.child_ids ++ [child_id])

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

  @supplier_actions [:commit, :push_back, :return, :create_child]
  @customer_actions [:amend, :accept, :reject, :cancel]
  @final_states [:accepted, :cancelled]
  @verbs %{
    create_child: "create a child Work Item under",
    cancel: "cancel",
    commit: "commit",
    push_back: "push back",
    return: "return",
    amend: "amend",
    accept: "accept",
    reject: "reject"
  }

  def check(item, action, actor) do
    with :ok <- authorize(item, action, actor), do: check_state(item, action)
  end

  def final?(item), do: item.state in @final_states

  def customer_user_id(%Scope{kind: :person, subject_id: id}), do: id
  def customer_user_id(_actor), do: nil

  defp authorize(item, action, actor) when action in @supplier_actions do
    if supplier?(item, actor),
      do: :ok,
      else: forbidden("Only the supplier of Work Item #{item.id} can #{@verbs[action]} it.")
  end

  defp authorize(item, action, actor) when action in @customer_actions do
    if customer?(item, actor),
      do: :ok,
      else: forbidden("Only the customer of Work Item #{item.id} can #{@verbs[action]} it.")
  end

  defp supplier?(item, %Scope{kind: :runner} = actor),
    do: actor.subject_id == to_string(item.id) and actor.station_id == item.station_id

  defp supplier?(_item, _actor), do: false

  defp customer?(%{parent_id: nil}, actor) when is_member(actor), do: true

  defp customer?(%{parent_id: parent_id} = item, %Scope{kind: :runner} = actor)
       when not is_nil(parent_id),
       do:
         actor.subject_id == to_string(parent_id) and actor.station_id == item.customer_station_id

  defp customer?(_item, _actor), do: false

  defp check_state(%{state: :pushed_back} = item, action) when action in [:commit, :push_back] do
    rule(
      "Your push back on Work Item #{item.id} is still waiting for your customer's reply. End your turn. The reply arrives in your inbox."
    )
  end

  defp check_state(%{state: state} = item, action)
       when action in [:commit, :push_back] and state != :in_handoff do
    rule(
      "You can only #{@verbs[action]} on Work Item #{item.id} during handoff, and it is currently #{state}."
    )
  end

  defp check_state(%{state: :in_handoff} = item, :amend) do
    rule(
      "Work Item #{item.id} is in handoff and has no push back waiting for your reply. Wait for its supplier to commit or push back, or send it an Ask."
    )
  end

  defp check_state(%{state: :in_review} = item, :amend) do
    rule(
      "Work Item #{item.id} has returned its result. Use accept(item_id) or reject(item_id, reason)."
    )
  end

  defp check_state(%{state: state} = item, :amend) when state in @final_states,
    do: rule("Work Item #{item.id} can no longer be amended because it is #{state}.")

  defp check_state(%{state: state} = item, :cancel) when state in @final_states,
    do: rule("Work Item #{item.id} can no longer be cancelled because it is #{state}.")

  defp check_state(item, :create_child),
    do: require_state(item, "create_work_item", [:in_handoff, :pushed_back, :in_work])

  defp check_state(item, action) when action in [:accept, :reject],
    do: require_state(item, action, [:in_review])

  defp check_state(item, :return), do: require_state(item, "return_result", [:in_work])
  defp check_state(_item, _action), do: :ok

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
  defp forbidden(message), do: {:error, {:forbidden, message}}
end
