defmodule Matara.Work.Policy do
  @moduledoc """
  Decides whether a caller may act on a Work Order. A member may submit one.
  On a Work Item it decides from the parts that never change after the Work
  Item is created.

  A Work Item's supplier is the runner of the Work Item itself on its Station. Its
  customer is the runner of its parent Work Item on the customer Station, or,
  for a root Work Item, a member.
  """

  import Matara.Access.Scope, only: [is_member: 1]

  alias Matara.Access.Scope

  @supplier_actions [:commit, :push_back, :return, :create_child]
  @customer_actions [:amend, :accept, :reject, :cancel]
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

  def authorize(scope, :submit_work_order) when is_member(scope), do: :ok
  def authorize(_scope, :submit_work_order), do: {:error, :forbidden}

  def authorize(scope, action, item) when action in @supplier_actions do
    if supplier?(item, scope),
      do: :ok,
      else: forbidden("Only the supplier of Work Item #{item.id} can #{@verbs[action]} it.")
  end

  def authorize(scope, action, item) when action in @customer_actions do
    if customer?(item, scope),
      do: :ok,
      else: forbidden("Only the customer of Work Item #{item.id} can #{@verbs[action]} it.")
  end

  def user_id(%Scope{kind: :person, subject_id: id}), do: id
  def user_id(_scope), do: nil

  defp supplier?(item, %Scope{kind: :runner} = scope),
    do: scope.subject_id == to_string(item.id) and scope.station_id == item.station_id

  defp supplier?(_item, _scope), do: false

  defp customer?(%{parent_id: nil}, scope) when is_member(scope), do: true

  defp customer?(%{parent_id: parent_id} = item, %Scope{kind: :runner} = scope)
       when not is_nil(parent_id),
       do:
         scope.subject_id == to_string(parent_id) and scope.station_id == item.customer_station_id

  defp customer?(_item, _scope), do: false

  defp forbidden(message), do: {:error, {:forbidden, message}}
end
