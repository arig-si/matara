defmodule Matara.Runtime do
  @moduledoc false

  @behaviour Bodyguard.Policy

  alias Matara.Repo
  alias Matara.Runtime.ApprovalHistory
  alias Matara.Runtime.Queries
  alias Matara.Runtime.RunnerPrincipal
  alias Matara.Runtime.UseCases
  alias Matara.Runtime.Views

  defdelegate authorize(action, scope, params), to: Matara.Runtime.Policy

  defdelegate fetch_runner_work_item(scope, work_item_id), to: UseCases.Runs
  defdelegate fetch_runner_station(scope, work_item_id), to: UseCases.Runs
  defdelegate list_runner_handoff_destinations(scope, work_item_id), to: UseCases.Runs
  defdelegate fetch_runner_revision(scope, work_item_id), to: UseCases.Runs
  defdelegate fetch_runner_floor(scope, work_item_id), to: UseCases.Runs
  defdelegate fetch_runner_setup(scope, work_item_id), to: UseCases.Runs
  defdelegate fetch_runner_skill_file(scope, work_item_id, name), to: UseCases.Runs
  defdelegate mcp_server_for_runner(scope, work_item_id, name), to: UseCases.Runs
  defdelegate extension_for_runner(scope, work_item_id, identifier), to: UseCases.Runs
  defdelegate report_heartbeat(scope, work_item_id, attrs), to: UseCases.Runs
  defdelegate list_runs(scope, floor_id, page), to: UseCases.Runs
  defdelegate get_current_run!(scope, work_item_id), to: UseCases.Runs
  defdelegate list_current_runs(scope, work_order_id, page), to: UseCases.Runs
  defdelegate park_runner(scope, work_item_id), to: UseCases.Runs
  defdelegate clear_parked(scope, work_item_id), to: UseCases.Runs
  defdelegate report_state(scope, work_item_id, attrs), to: UseCases.Runs
  defdelegate report_session(scope, work_item_id, attrs), to: UseCases.Runs
  defdelegate retry_runner(scope, work_item_id, attrs), to: UseCases.Runs
  defdelegate mint_runner_token(scope, work_item_id, attrs), to: UseCases.Runs
  defdelegate revoke_runner_token(scope, token), to: UseCases.Runs

  defdelegate authenticate_runner_token(token), to: UseCases.Runs
  defdelegate parse_runner_principal(principal), to: RunnerPrincipal, as: :from_principal
  defdelegate refresh_runner_scope(scope, token), to: UseCases.Runs

  defdelegate append_transcript(scope, work_item_id, attrs), to: UseCases.Transcripts
  defdelegate read_transcript(scope, work_item_id, requested_attempt), to: UseCases.Transcripts

  defdelegate raise_approval_request(scope, work_item_id, attrs), to: UseCases.Approvals

  defdelegate fetch_runner_approval_request(scope, work_item_id, id, attrs),
    to: UseCases.Approvals

  defdelegate close_approval_request(scope, work_item_id, id, attrs), to: UseCases.Approvals
  defdelegate record_untranslatable_permission(scope, work_item_id, attrs), to: UseCases.Approvals
  defdelegate approval_revision(scope, work_item_id), to: UseCases.Approvals
  defdelegate list_approval_requests(scope, page), to: UseCases.Approvals
  defdelegate get_approval_request!(scope, id), to: UseCases.Approvals
  defdelegate answer_approval_request(scope, id, attrs), to: UseCases.Approvals

  def approvals_waiting_by_work_order(scope),
    do: scope |> UseCases.Approvals.answerable() |> Queries.Approvals.waiting_by_work_order()

  defdelegate list_approval_history(scope, work_order_id, page), to: UseCases.Approvals
  defdelegate approval_history(work_order_id), to: ApprovalHistory, as: :list
  defdelegate approval_history_kinds, to: ApprovalHistory, as: :kinds
  defdelegate subscribe_approval_history(work_order_id), to: ApprovalHistory, as: :subscribe
  defdelegate unsubscribe_approval_history(work_order_id), to: ApprovalHistory, as: :unsubscribe
  defdelegate subscribe_approval_work_orders, to: ApprovalHistory, as: :subscribe_work_orders
  def current_run(work_item_id), do: Repo.get(Views.CurrentRun, work_item_id)
  defdelegate current_runs(work_item_ids), to: UseCases.Runs
  defdelegate setup_output(current_run), to: UseCases.Runs
  defdelegate parked_since(current_run), to: Views.CurrentRun
end
