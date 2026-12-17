defmodule Matara.Work.Policy do
  @moduledoc false
  @behaviour Bodyguard.Policy

  import Matara.Access.Scope, only: [is_member: 1]

  alias Matara.Access.Scope
  alias Matara.Work.Queries
  alias Matara.Work.Worker

  @item_reads %{
    get_work_item: "read",
    list_children: "list the children of",
    get_budget: "read the budget of"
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

  @order_reads %{
    get_work_order: "read",
    subscribe_history: "follow the History of",
    fetch_repository: "fetch from the Repositories of"
  }

  @order_user_reads %{
    list_history: "read the History of",
    list_work_items: "list the Work Items of",
    list_troubled_work_items: "list the troubled Work Items of",
    list_asks: "list the Asks of",
    list_addressed_open_asks: "list the open Asks of"
  }

  @user_actions [
    :list_screen_work_orders,
    :needs_you_work_order_count,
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
    Worker.worker?(item, scope) ||
      forbidden("Only the Worker of Work Item #{item.id} can #{@worker_actions[action]}")
  end

  def authorize(action, scope, item) when is_map_key(@customer_actions, action) do
    customer?(item, scope) ||
      forbidden("Only the customer of Work Item #{item.id} can #{@customer_actions[action]} it.")
  end

  def authorize(:clear_blocker, scope, _item) when is_member(scope), do: true

  def authorize(:clear_blocker, scope, item) do
    (Worker.worker?(item, scope) or customer?(item, scope)) ||
      forbidden(
        "Only a member, the customer or the Worker of Work Item #{item.id} can clear its Blockers."
      )
  end

  def authorize(:get_blocker, scope, item) do
    (reader?(item, scope) or customer?(item, scope)) ||
      forbidden(
        "Only a user, the customer or the Worker of Work Item #{item.id} can read its Blockers."
      )
  end

  def authorize(:post_ask, scope, item) do
    (Worker.worker?(item, scope) or Worker.worker_of?(item.parent_id, scope)) ||
      forbidden(
        "Only the Worker of Work Item #{item.id} or the Worker of its parent can ask about it."
      )
  end

  def authorize(:list_repositories, scope, work_order),
    do: order_reader(scope, work_order, "list the Repositories of")

  def authorize(:push_repository, scope, work_order) do
    Worker.works_in?(work_order.id, scope) ||
      forbidden(
        "Only the Worker of a Work Item of Work Order #{work_order.id} can push to its " <>
          "Repositories."
      )
  end

  def authorize(action, %Scope{kind: :user}, _work_order)
      when is_map_key(@order_user_reads, action), do: true

  def authorize(action, _scope, work_order) when is_map_key(@order_user_reads, action),
    do: forbidden("Only a user can #{@order_user_reads[action]} Work Order #{work_order.id}.")

  def authorize(action, scope, work_order) when is_map_key(@order_reads, action),
    do: order_reader(scope, work_order, @order_reads[action])

  def authorize(:get_ask, %Scope{kind: :user}, _ask), do: true

  def authorize(:get_ask, scope, ask) do
    (Queries.Asks.ask_addressed_to?(ask, scope) or
       Worker.worker_of?(ask.asking_work_item_id, scope)) ||
      forbidden("Only a user, its asker or its addressee can read Ask #{ask.id}.")
  end

  def authorize(:answer, scope, ask) do
    Queries.Asks.ask_addressed_to?(ask, scope) ||
      forbidden("Ask #{ask.id} is not addressed to you.")
  end

  def authorize(_action, _scope, _params), do: false

  def customer?(%{parent_id: nil}, scope) when is_member(scope), do: true
  def customer?(%{parent_id: nil}, _scope), do: false
  def customer?(%{parent_id: parent_id}, scope), do: Worker.worker_of?(parent_id, scope)

  defp reader?(_item, %Scope{kind: :user}), do: true
  defp reader?(item, scope), do: Worker.worker?(item, scope)

  defp order_reader(%Scope{kind: :user}, _work_order, _verb), do: true

  defp order_reader(scope, work_order, verb) do
    Worker.works_in?(work_order.id, scope) ||
      forbidden(
        "Only a user or the Worker of a Work Item of Work Order #{work_order.id} can #{verb} it."
      )
  end

  defp forbidden(message), do: {:error, {:forbidden, message}}
end
