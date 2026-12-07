defmodule Matara.Work.Policy do
  @moduledoc """
  Decides whether a caller may act on a Work Order. A member may submit one.
  On a Work Item it decides from the parts that never change after the Work
  Item is created.

  A Work Item's supplier is the runner of the Work Item itself on its Station. Its
  customer is the runner of its parent Work Item on the customer Station, or,
  for a root Work Item, a member.

  The supplier of a Work Item reads its inbox and its input Files and reports
  its spend. Its customer changes its budget, where a runner may only add to
  it, and its profile.

  The supplier of a Work Item appends to its transcript. Every person reads it,
  and no runner or runtime does.

  The supplier of a Work Item reports its heartbeat and its session, parks
  itself and clears its parked mark. The runtime reports the heartbeats of
  every runner of a Floor and the actual state of every Work Item, lists the
  Runs of a Floor and mints runner tokens. An admin revokes a runner token.
  Only an owner retries the held runner of a Work Item.

  The supplier of a Work Item claims its approvals, reads and releases its
  claim, raises, reads and closes its ApprovalRequests, records a permission it
  could not translate into one and reads the revision of its approvals.

  A person reads, lists, answers and counts the ApprovalRequests of the Work
  Orders they are the customer of, or submitted when they have no customer; an
  owner does so for every Work Order. No runner or runtime does.

  The supplier of a Work Item creates a Repository of its Work Order. A person
  or a runner fetches from a Repository and only a runner pushes to one.

  The supplier of a Work Item may ask its customer, and the runner of its parent
  may ask its supplier; a member may not ask. Only the one an Ask is addressed
  to may answer it: the runner of that Work Item on that Station, or the person,
  where an owner answers for every person.
  """

  import Matara.Access.Scope, only: [is_admin: 1, is_member: 1]

  alias Matara.Access.Scope

  @supplier_actions [
    :commit,
    :push_back,
    :return,
    :create_child,
    :report_spend,
    :read_inbox,
    :report_heartbeat,
    :park,
    :clear_parked,
    :report_session,
    :append_transcript,
    :read_input,
    :read_approval_claim,
    :claim_approvals,
    :release_approvals,
    :raise_approval_request,
    :read_approval_request,
    :close_approval_request,
    :record_untranslatable_permission,
    :read_approval_revision,
    :create_repository
  ]
  @customer_actions [:amend, :accept, :reject, :cancel, :change_budget, :change_profile]
  @runtime_actions [:report_heartbeats, :report_actual, :list_runs, :mint_runner_token]
  @verbs %{
    report_heartbeat: "report a heartbeat for",
    park: "park the runner of",
    clear_parked: "clear the parked mark of",
    report_session: "report the session of",
    append_transcript: "append to the transcript of",
    report_spend: "report spend on",
    read_inbox: "read the inbox of",
    change_budget: "change the budget of",
    change_profile: "change the profile of",
    read_input: "read the input Files of",
    read_approval_claim: "read the approval claim of",
    claim_approvals: "claim the approvals of",
    release_approvals: "release the approvals of",
    raise_approval_request: "raise an ApprovalRequest on",
    read_approval_request: "read the ApprovalRequests of",
    close_approval_request: "close an ApprovalRequest of",
    record_untranslatable_permission: "record an untranslatable permission on",
    read_approval_revision: "read the approval revision of",
    create_repository: "create a Repository on",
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

  def authorize(scope, :revoke_runner_token) when is_admin(scope), do: :ok
  def authorize(_scope, :revoke_runner_token), do: {:error, :forbidden}

  def authorize(%Scope{kind: :person}, :read_transcript), do: :ok
  def authorize(_scope, :read_transcript), do: {:error, :forbidden}

  def authorize(%Scope{kind: kind}, :fetch_repository) when kind in [:person, :runner], do: :ok
  def authorize(_scope, :fetch_repository), do: {:error, :forbidden}

  def authorize(%Scope{kind: :runner}, :push_repository), do: :ok
  def authorize(_scope, :push_repository), do: {:error, :forbidden}

  def authorize(%Scope{kind: :runtime}, action) when action in @runtime_actions, do: :ok
  def authorize(_scope, action) when action in @runtime_actions, do: {:error, :forbidden}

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

  def authorize(%Scope{kind: :person, role: :owner}, :retry_runner, _item), do: :ok

  def authorize(_scope, :retry_runner, item),
    do: forbidden("Only an owner can retry the runner of Work Item #{item.id}.")

  def authorize(scope, :answer, ask) do
    if addressed_to?(ask, scope),
      do: :ok,
      else: forbidden("Ask #{ask.id} is not addressed to you.")
  end

  def authorize_budget_change(%Scope{kind: :runner}, delta) when delta <= 0,
    do: {:error, {:rule, "A Station can only add budget to a child item."}}

  def authorize_budget_change(_scope, _delta), do: :ok

  def ask_to(scope, item) do
    cond do
      supplier?(item, scope) ->
        {:ok, :customer}

      match?(%Scope{kind: :runner}, scope) and customer?(item, scope) ->
        {:ok, :supplier}

      true ->
        forbidden(
          "Only the supplier of Work Item #{item.id} or the runner of its parent can ask about it."
        )
    end
  end

  def approvals_for(%Scope{kind: :person, role: :owner}), do: :all
  def approvals_for(%Scope{kind: :person, subject_id: id}), do: {:customer, id}
  def approvals_for(_scope), do: :none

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

  defp addressed_to?(%{asked_to_kind: :station} = ask, %Scope{kind: :runner} = scope),
    do:
      scope.station_id == ask.asked_to_id and
        scope.subject_id == to_string(ask.asked_to_work_item_id)

  defp addressed_to?(%{asked_to_kind: :user}, %Scope{kind: :person, role: :owner}), do: true

  defp addressed_to?(%{asked_to_kind: :user} = ask, %Scope{kind: :person} = scope),
    do: scope.subject_id == ask.asked_to_id

  defp addressed_to?(_ask, _scope), do: false

  defp forbidden(message), do: {:error, {:forbidden, message}}
end
