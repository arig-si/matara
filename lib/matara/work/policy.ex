defmodule Matara.Work.Policy do
  @moduledoc false
  @behaviour Bodyguard.Policy

  import Matara.Access.Scope, only: [is_member: 1]

  alias Matara.Access.Principal
  alias Matara.Access.Scope

  @item_reads %{
    list_children: "list the children of",
    fetch_budget: "read the budget of"
  }

  @worker_actions %{
    commit: "commit it.",
    push_back: "push back it.",
    return: "return it.",
    create_child: "create a child Work Item under it.",
    report_spend: "report spend on it.",
    read_inbox: "read the inbox of it.",
    read_input: "read the input Files of it.",
    create_repository: "create a Repository on it.",
    raise_blocker: "raise a Blocker on it.",
    upsert_work_parts: "change the Work Parts of it.",
    list_work_parts: "list the Work Parts of it.",
    read_worker_view: "read the Worker's view of it.",
    read_wake: "read the wake of it."
  }

  @customer_actions %{
    amend: "amend",
    accept: "accept",
    reject: "reject",
    cancel: "cancel",
    change_budget: "change the budget of"
  }

  @order_user_reads %{
    list_history: "read the History of",
    list_work_items: "list the Work Items of",
    list_asks: "list the Asks of",
    list_addressed_open_asks: "list the open Asks of"
  }

  @user_actions [
    :list_screen_work_orders,
    :floor_work_order_stats
  ]

  @impl true
  def authorize(:submit_work_order, scope, _params) when is_member(scope), do: true

  def authorize(:list_work_orders, %Scope{kind: :user}, _params), do: true

  def authorize(:list_work_orders, _scope, _params),
    do: forbidden("Only a user can list Work Orders.")

  def authorize(:assign_worker, %Scope{kind: :runtime}, _item), do: true

  def authorize(:raise_blocker, %Scope{kind: :system}, _item), do: true

  def authorize(action, %Scope{kind: :user}, _params) when action in @user_actions, do: true

  def authorize(action, scope, item) when is_map_key(@item_reads, action) do
    reader?(item, scope) ||
      forbidden(
        "Only a user or the Worker of Work Item #{item.id} can #{@item_reads[action]} it."
      )
  end

  def authorize(action, scope, item) when is_map_key(@worker_actions, action) do
    worker?(item, scope) ||
      forbidden("Only the Worker of Work Item #{item.id} can #{@worker_actions[action]}")
  end

  def authorize(action, scope, item) when is_map_key(@customer_actions, action) do
    customer?(item, scope) ||
      forbidden("Only the customer of Work Item #{item.id} can #{@customer_actions[action]} it.")
  end

  def authorize(:clear_blocker, scope, _item) when is_member(scope), do: true

  def authorize(:clear_blocker, scope, item) do
    (worker?(item, scope) or customer?(item, scope)) ||
      forbidden(
        "Only a member, the customer or the Worker of Work Item #{item.id} can clear its Blockers."
      )
  end

  def authorize(:post_ask, scope, item) do
    (worker?(item, scope) or worker_of?(item.parent_id, scope)) ||
      forbidden(
        "Only the Worker of Work Item #{item.id} or the Worker of its parent can ask about it."
      )
  end

  def authorize(:push_repository, %Scope{kind: :runner}, _order), do: true

  def authorize(:push_repository, _scope, order),
    do:
      forbidden(
        "Only the Worker of a Work Item of Work Order #{order.id} can push to its Repositories."
      )

  def authorize(action, %Scope{kind: :user}, _order) when is_map_key(@order_user_reads, action),
    do: true

  def authorize(action, _scope, order) when is_map_key(@order_user_reads, action),
    do: forbidden("Only a user can #{@order_user_reads[action]} Work Order #{order.id}.")

  def authorize(:fetch_ask, %Scope{kind: :user}, _ask), do: true

  def authorize(:fetch_ask, scope, ask) do
    (ask_addressed_to?(ask, scope) or worker_of?(ask.asking_work_item_id, scope)) ||
      forbidden("Only a user, its asker or its addressee can read Ask #{ask.id}.")
  end

  def authorize(:answer, scope, ask) do
    ask_addressed_to?(ask, scope) ||
      forbidden("Ask #{ask.id} is not addressed to you.")
  end

  def authorize(_action, _scope, _params), do: false

  def customer?(%{parent_id: nil}, scope) when is_member(scope), do: true
  def customer?(%{parent_id: nil}, _scope), do: false
  def customer?(%{parent_id: parent_id}, scope), do: worker_of?(parent_id, scope)

  def principal(%Scope{principal: %Principal{} = principal}) do
    {:ok, worker} = Principal.dump(principal)
    worker
  end

  def principal(_scope), do: nil

  def worker?(%{worker: worker}, scope) when is_binary(worker), do: worker == principal(scope)
  def worker?(_item, _scope), do: false

  def worker_of?(nil, _scope), do: false
  def worker_of?(work_item_id, scope), do: principal(scope) == "runner:#{work_item_id}"

  def ask_addressed_to?(%{asked_to_kind: :user}, %Scope{kind: :user, role: :owner}), do: true

  def ask_addressed_to?(%{asked_to_kind: :user} = ask, %Scope{kind: :user} = scope),
    do: scope.subject_id == ask.asked_to_id

  def ask_addressed_to?(%{asked_to_kind: :user}, _scope), do: false

  def ask_addressed_to?(%{asked_to_kind: :station} = ask, scope),
    do: worker_of?(ask.asked_to_work_item_id, scope)

  defp reader?(_item, %Scope{kind: :user}), do: true
  defp reader?(item, scope), do: worker?(item, scope)

  defp forbidden(message), do: {:error, {:forbidden, message}}
end
