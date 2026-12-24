defmodule Matara.Runtime do
  @moduledoc false

  @behaviour Bodyguard.Policy

  alias Matara.Runtime.ApprovalHistory
  alias Matara.Runtime.Queries
  alias Matara.Runtime.UseCases

  defdelegate authorize(action, scope, params), to: Matara.Runtime.Policy

  defdelegate get_current_run!(scope, work_item_id), to: UseCases.Runs
  defdelegate list_current_runs(scope, work_order_id, page), to: UseCases.Runs

  defdelegate read_transcript(scope, work_item_id, requested_attempt), to: UseCases.Transcripts

  defdelegate list_approval_requests(scope, page), to: UseCases.Approvals
  defdelegate get_approval_request!(scope, id), to: UseCases.Approvals
  defdelegate answer_approval_request(scope, id, attrs), to: UseCases.Approvals

  def approvals_waiting_by_work_order(scope),
    do: scope |> UseCases.Approvals.answerable() |> Queries.Approvals.waiting_by_work_order()

  defdelegate list_approval_history(scope, work_order_id, page), to: UseCases.Approvals
  defdelegate approval_history(work_order_id), to: ApprovalHistory, as: :list
  defdelegate subscribe_approval_history(work_order_id), to: ApprovalHistory, as: :subscribe
  defdelegate unsubscribe_approval_history(work_order_id), to: ApprovalHistory, as: :unsubscribe
  defdelegate subscribe_approval_work_orders, to: ApprovalHistory, as: :subscribe_work_orders
  defdelegate current_runs(work_item_ids), to: UseCases.Runs
end
