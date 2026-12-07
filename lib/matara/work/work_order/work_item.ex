defmodule Matara.Work.WorkOrder.WorkItem do
  @moduledoc """
  A Work Item inside the `Matara.Work.WorkOrder` aggregate, with the rules that
  decide who may act on it and in which states.

  Its supplier is the runner of the Work Item itself on its Station. Its
  customer is the runner of its parent Work Item on the customer Station, or,
  for a root Work Item, a member.
  """

  import Matara.Access.Scope, only: [is_member: 1]

  alias Matara.Access.Scope

  defstruct [
    :id,
    :work_order_id,
    :parent_id,
    :station_id,
    :customer_station_id,
    :title,
    :request,
    :acceptance,
    :profile,
    :budget_nano,
    :commitment,
    :result,
    :returned_attempt,
    state: :in_handoff,
    attempt: 1,
    push_back_count: 0
  ]

  @supplier_actions [:commit, :push_back, :return]
  @customer_actions [:amend, :accept, :reject]
  @final_states [:accepted, :cancelled]
  @verbs %{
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
