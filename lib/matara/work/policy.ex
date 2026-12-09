defmodule Matara.Work.Policy do
  @moduledoc """
  Decides whether a caller may act on a Work Item in the actions not yet in a
  slice of `Matara.Work.UseCases`. The supplier and the customer of a Work Item
  are those of `Matara.Work.UseCases.WorkItems`.

  The supplier of a Work Item reads its input Files.

  The supplier of a Work Item claims its approvals, reads and releases its
  claim, raises, reads and closes its ApprovalRequests, records a permission it
  could not translate into one and reads the revision of its approvals.

  A person reads, lists, answers and counts the ApprovalRequests of the Work
  Orders they are the customer of, or submitted when they have no customer; an
  owner does so for every Work Order. No runner or runtime does.

  The supplier of a Work Item creates a Repository of its Work Order. A person
  or a runner fetches from a Repository and only a runner pushes to one.
  """

  import Matara.Work.UseCases.WorkItems, only: [supplier?: 2]

  alias Matara.Access.Scope

  @supplier_actions [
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
  @verbs %{
    read_input: "read the input Files of",
    read_approval_claim: "read the approval claim of",
    claim_approvals: "claim the approvals of",
    release_approvals: "release the approvals of",
    raise_approval_request: "raise an ApprovalRequest on",
    read_approval_request: "read the ApprovalRequests of",
    close_approval_request: "close an ApprovalRequest of",
    record_untranslatable_permission: "record an untranslatable permission on",
    read_approval_revision: "read the approval revision of",
    create_repository: "create a Repository on"
  }

  def authorize(%Scope{kind: kind}, :fetch_repository) when kind in [:person, :runner], do: :ok
  def authorize(_scope, :fetch_repository), do: {:error, :forbidden}

  def authorize(%Scope{kind: :runner}, :push_repository), do: :ok
  def authorize(_scope, :push_repository), do: {:error, :forbidden}

  def authorize(scope, action, item) when action in @supplier_actions do
    if supplier?(item, scope),
      do: :ok,
      else: forbidden("Only the supplier of Work Item #{item.id} can #{@verbs[action]} it.")
  end

  def approvals_for(%Scope{kind: :person, role: :owner}), do: :all
  def approvals_for(%Scope{kind: :person, subject_id: id}), do: {:customer, id}
  def approvals_for(_scope), do: :none

  defp forbidden(message), do: {:error, {:forbidden, message}}
end
