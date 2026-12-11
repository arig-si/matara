defmodule Matara.Work.Policy do
  @moduledoc false
  @behaviour Bodyguard.Policy

  import Ecto.Query, only: [where: 3]
  import Matara.Access.Scope, only: [is_admin: 1, is_member: 1]

  alias Matara.Access.Scope
  alias Matara.Repo
  alias Matara.Work.ApprovalRequest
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
    report_heartbeat: "report a heartbeat for it.",
    park: "park the runner of it.",
    clear_parked: "clear the parked mark of it.",
    report_session: "report the session of it.",
    read_runner_view: "read the runner's view of it.",
    read_inbox: "read the inbox of it.",
    read_extension: "read the extensions of it.",
    raise_approval_request: "raise an ApprovalRequest on it.",
    read_approval_request: "read the ApprovalRequests of it.",
    close_approval_request: "close an ApprovalRequest of it.",
    record_untranslatable_permission: "record an untranslatable permission on it.",
    read_approval_revision: "read the approval revision of it.",
    read_input: "read the input Files of it.",
    append_transcript: "append to the transcript of it.",
    create_repository: "create a Repository on it.",
    raise_blocker: "raise a Blocker on it."
  }

  @customer_actions %{
    amend: "amend",
    accept: "accept",
    reject: "reject",
    cancel: "cancel",
    change_budget: "change the budget of",
    change_profile: "change the profile of"
  }

  @order_reads %{
    get_work_order: "read",
    list_history: "read the History of",
    subscribe_history: "follow the History of",
    list_work_items: "list the Work Items of",
    list_troubled_work_items: "list the troubled Work Items of",
    list_asks: "list the Asks of",
    list_addressed_open_asks: "list the open Asks of",
    fetch_repository: "fetch from the Repositories of"
  }

  @user_actions [
    :list_screen_work_orders,
    :needs_you_work_order_count,
    :floor_work_order_stats,
    :list_approval_requests
  ]
  @runtime_actions [:report_heartbeats, :report_actual, :list_runs, :mint_runner_token]

  @impl true
  def authorize(:submit_work_order, scope, _params) when is_member(scope), do: true

  def authorize(:list_work_orders, %Scope{kind: :user}, _params), do: true
  def authorize(:list_work_orders, %Scope{principal: %{}}, _params), do: true

  def authorize(:assign_worker, %Scope{kind: kind}, _item) when kind in [:runtime, :system],
    do: true

  def authorize(:raise_blocker, %Scope{kind: :system}, _item), do: true

  def authorize(action, %Scope{kind: :user}, _params) when action in @user_actions, do: true
  def authorize(action, %Scope{kind: :runtime}, _params) when action in @runtime_actions, do: true
  def authorize(:revoke_runner_token, scope, _params) when is_admin(scope), do: true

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

  def authorize(:post_ask, scope, item) do
    (Worker.worker?(item, scope) or Worker.worker_of?(item.parent_id, scope)) ||
      forbidden(
        "Only the Worker of Work Item #{item.id} or the Worker of its parent can ask about it."
      )
  end

  def authorize(:read_transcript, %Scope{kind: :user}, _item), do: true

  def authorize(:read_transcript, _scope, item),
    do: forbidden("Only a user can read the transcript of Work Item #{item.id}.")

  def authorize(:list_repositories, scope, work_order),
    do: order_reader(scope, work_order, "list the Repositories of")

  def authorize(:push_repository, scope, work_order) do
    Worker.works_in?(work_order.id, scope) ||
      forbidden(
        "Only the Worker of a Work Item of Work Order #{work_order.id} can push to its " <>
          "Repositories."
      )
  end

  def authorize(:list_waiting_approval_requests, %Scope{kind: :user}, _work_order), do: true

  def authorize(action, scope, work_order) when is_map_key(@order_reads, action),
    do: order_reader(scope, work_order, @order_reads[action])

  def authorize(:answer, scope, ask) do
    Queries.Asks.ask_addressed_to?(ask, scope) ||
      forbidden("Ask #{ask.id} is not addressed to you.")
  end

  def authorize(action, %Scope{kind: :user} = scope, %ApprovalRequest{} = request)
      when action in [:get_approval_request, :answer_approval_request] do
    answerable?(scope, request) ||
      forbidden(
        "Only the customer of Work Order #{request.work_order_id} or an owner can " <>
          "answer ApprovalRequest #{request.id}."
      )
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

  defp answerable?(scope, %{id: id}),
    do: Repo.exists?(where(Queries.Approvals.answerable(scope), [request], request.id == ^id))

  defp forbidden(message), do: {:error, {:forbidden, message}}
end
