defmodule Matara.Work do
  @moduledoc false

  @behaviour Bodyguard.Policy

  alias Matara.Work.AttachmentInput
  alias Matara.Work.Ids
  alias Matara.Work.Queries
  alias Matara.Work.RunnerPrincipal
  alias Matara.Work.UseCases
  alias Matara.Work.Views

  defdelegate authorize(action, scope, params), to: Matara.Work.Policy

  defdelegate get_work_order!(scope, id), to: UseCases.WorkOrders
  defdelegate list_work_orders(scope, page), to: UseCases.WorkOrders
  defdelegate list_screen_work_orders(scope, limit), to: UseCases.WorkOrders
  defdelegate needs_you_work_order_count(scope), to: UseCases.WorkOrders
  defdelegate floor_work_order_stats(scope, floor_ids), to: UseCases.WorkOrders
  defdelegate floor_has_work_orders?(floor_id), to: Queries.WorkOrders
  defdelegate subscribe_work_orders, to: Queries.WorkOrders
  defdelegate root_push_back(work_order_id), to: Queries.WorkOrders
  defdelegate list_history(scope, work_order_id, page), to: UseCases.WorkOrders
  defdelegate history_kinds, to: Queries.WorkOrders
  defdelegate subscribe_history(scope, work_order_id), to: UseCases.WorkOrders
  defdelegate unsubscribe_history(work_order_id), to: Queries.WorkOrders

  defdelegate get_work_item!(scope, id), to: UseCases.WorkItems
  defdelegate list_work_items(scope, work_order_id, page), to: UseCases.WorkItems
  defdelegate list_children(scope, parent_id, page), to: UseCases.WorkItems
  defdelegate get_budget(scope, work_item_id), to: UseCases.WorkItems
  defdelegate list_troubled_work_items(scope, work_order_id, page), to: UseCases.WorkItems

  defdelegate list_asks(scope, work_order_id, page), to: UseCases.Asks
  defdelegate list_addressed_open_asks(scope, work_order_id, page), to: UseCases.Asks
  defdelegate ask_recipient_name(ask), to: Queries.Asks
  defdelegate ask_addressed_to?(ask, scope), to: Queries.Asks

  defdelegate submit_work_order(scope, attrs, opts \\ []), to: UseCases.WorkOrders

  defdelegate commit_work_item(scope, work_item_id, attrs, opts \\ []), to: UseCases.WorkItems
  defdelegate push_back_work_item(scope, work_item_id, attrs, opts \\ []), to: UseCases.WorkItems
  defdelegate amend_work_item(scope, work_item_id, attrs, opts \\ []), to: UseCases.WorkItems
  defdelegate return_work_item(scope, work_item_id, attrs, opts \\ []), to: UseCases.WorkItems
  defdelegate accept_work_item(scope, work_item_id, attrs, opts \\ []), to: UseCases.WorkItems
  defdelegate reject_work_item(scope, work_item_id, attrs, opts \\ []), to: UseCases.WorkItems
  defdelegate cancel_work_item(scope, work_item_id, attrs, opts \\ []), to: UseCases.WorkItems
  defdelegate create_child(scope, parent_id, attrs), to: UseCases.WorkItems
  defdelegate create_child_work_item(scope, parent_id, attrs, opts \\ []), to: UseCases.WorkItems
  defdelegate change_profile(scope, work_item_id, attrs, opts \\ []), to: UseCases.WorkItems
  defdelegate report_spend(scope, work_item_id, attrs, opts \\ []), to: UseCases.WorkItems
  defdelegate assign_worker(scope, work_item_id, worker), to: UseCases.WorkItems
  defdelegate raise_blocker(scope, work_item_id, attrs), to: UseCases.WorkItems
  defdelegate clear_blocker(scope, work_item_id, blocker_id, attrs), to: UseCases.WorkItems
  defdelegate change_budget(scope, work_item_id, attrs, opts \\ []), to: UseCases.WorkItems
  defdelegate act(scope, work_item_id, action, attrs), to: UseCases.WorkItems

  defdelegate list_unread_entries(scope, work_item_id), to: UseCases.Inbox
  defdelegate mark_entries_read(scope, work_item_id, position), to: UseCases.Inbox
  defdelegate read_inbox(scope, work_item_id), to: UseCases.Inbox
  defdelegate subscribe_inbox(scope, work_item_id), to: UseCases.Inbox
  defdelegate unsubscribe_inbox(work_item_id), to: UseCases.Inbox

  defdelegate post_ask(scope, work_item_id, attrs), to: UseCases.Asks
  defdelegate post_answer(scope, ask_id, attrs), to: UseCases.Asks
  defdelegate answer_ask(scope, ask_id, attrs, opts \\ []), to: UseCases.Asks

  defdelegate get_runner_view(scope, work_item_id), to: UseCases.Runners
  defdelegate get_runner_bootstrap(scope, work_item_id), to: UseCases.Runners
  defdelegate get_runner_wake(scope, work_item_id), to: UseCases.Runners
  defdelegate extension_for_runner(scope, work_item_id, identifier), to: UseCases.Runners
  defdelegate report_heartbeat(scope, work_item_id, attrs), to: UseCases.Runners
  defdelegate report_heartbeats(scope, floor_id, attrs), to: UseCases.Runners
  defdelegate list_runs(scope, floor_id, page), to: UseCases.Runners
  defdelegate park_runner(scope, work_item_id), to: UseCases.Runners
  defdelegate clear_parked(scope, work_item_id), to: UseCases.Runners
  defdelegate report_actual(scope, work_item_id, attrs), to: UseCases.Runners
  defdelegate report_session(scope, work_item_id, attrs), to: UseCases.Runners
  defdelegate retry_runner(scope, work_item_id, attrs), to: UseCases.Runners
  defdelegate mint_runner_token(scope, work_item_id, attrs), to: UseCases.Runners
  defdelegate revoke_runner_token(scope, token), to: UseCases.Runners

  defdelegate authenticate_runner_token(token), to: Queries.Runners
  defdelegate parse_runner_principal(principal), to: RunnerPrincipal, as: :from_principal
  defdelegate refresh_runner_scope(scope, token), to: Queries.Runners
  defdelegate runner_command_allowed(scope), to: Queries.Runners
  defdelegate work_item_ended?(item), to: Queries.Runners
  defdelegate subscribe_work_item_ended(work_item_id), to: Queries.Runners
  defdelegate unsubscribe_work_item_ended(work_item_id), to: Queries.Runners

  defdelegate append_transcript(scope, work_item_id, attrs), to: UseCases.Transcripts
  defdelegate read_transcript(scope, work_item_id, requested_attempt), to: UseCases.Transcripts

  defdelegate get_input_file(scope, work_item_id, sha256), to: UseCases.Attachments
  defdelegate attached_files(scope), to: Queries.Attachments
  defdelegate validate_attachment_input(entries), to: AttachmentInput, as: :validate_input

  defdelegate authorize_repository_creation(scope, work_item_id), to: UseCases.Repositories

  defdelegate authorize_repository_access(scope, action, work_order_id),
    to: UseCases.Repositories

  defdelegate record_repository_created(work_order, repository), to: UseCases.Repositories
  defdelegate notify_repository_created(work_order), to: UseCases.Repositories

  defdelegate raise_approval_request(scope, work_item_id, attrs), to: UseCases.Approvals

  defdelegate get_runner_approval_request(scope, work_item_id, id), to: UseCases.Approvals

  defdelegate close_approval_request(scope, work_item_id, id), to: UseCases.Approvals
  defdelegate record_untranslatable_permission(scope, work_item_id, attrs), to: UseCases.Approvals
  defdelegate approval_revision(scope, work_item_id), to: UseCases.Approvals
  defdelegate list_approval_requests(scope, page), to: UseCases.Approvals
  defdelegate get_approval_request!(scope, id), to: UseCases.Approvals
  defdelegate answer_approval_request(scope, id, attrs), to: UseCases.Approvals
  defdelegate list_waiting_approval_requests(scope, work_order_id, page), to: UseCases.Approvals
  defdelegate work_order_approval_waiting?(work_order_id), to: Queries.Approvals
  defdelegate approval_waiting_work_item_ids(work_item_ids), to: Queries.Approvals

  defdelegate parse_work_item_id(id), to: Ids
  defdelegate parse_ask_id(id), to: Ids
  defdelegate work_item_wanted(row), to: Views.WorkItemWanted, as: :wanted
  defdelegate setup_output(runner), to: Views.WorkItemRunner
end
