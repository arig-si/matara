defmodule Matara.Work.Policy do
  @moduledoc """
  Decides whether a caller may act on a Work Item in the actions not yet in a
  slice of `Matara.Work.UseCases`. The supplier and the customer of a Work Item
  are those of `Matara.Work.UseCases.WorkItems`.

  The supplier of a Work Item reads its input Files, the runner's view of it
  and its wake.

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
  """

  import Matara.Access.Scope, only: [is_admin: 1]
  import Matara.Work.UseCases.WorkItems, only: [supplier?: 2, customer?: 2]

  alias Matara.Access.Scope

  @supplier_actions [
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
    :create_repository,
    :read_runner_view
  ]
  @runtime_actions [:report_heartbeats, :report_actual, :list_runs, :mint_runner_token]
  @verbs %{
    read_inbox: "read the inbox of",
    report_heartbeat: "report a heartbeat for",
    park: "park the runner of",
    clear_parked: "clear the parked mark of",
    report_session: "report the session of",
    append_transcript: "append to the transcript of",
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
    read_runner_view: "read the runner's view of"
  }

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

  def authorize(%Scope{kind: :person, role: :owner}, :retry_runner, _item), do: :ok

  def authorize(scope, :retry_runner, item) do
    if customer?(item, scope),
      do: :ok,
      else:
        forbidden("Only an owner or the customer can retry the runner of Work Item #{item.id}.")
  end

  def approvals_for(%Scope{kind: :person, role: :owner}), do: :all
  def approvals_for(%Scope{kind: :person, subject_id: id}), do: {:customer, id}
  def approvals_for(_scope), do: :none

  defp forbidden(message), do: {:error, {:forbidden, message}}
end
