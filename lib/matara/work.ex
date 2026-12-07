defmodule Matara.Work do
  @moduledoc "Work Orders, their item trees, and the commands that change them."

  alias Matara.Work.{
    Access,
    Ask,
    Attachments,
    Event,
    Evented,
    Events,
    GitStorage,
    Item,
    Queries,
    UseCases
  }

  defdelegate ask_recipient(ask), to: Ask, as: :recipient
  defdelegate ask_addressed_to?(ask, scope), to: Ask, as: :addressed_to?
  defdelegate addressed_open_asks_by_order(scope), to: Queries.Asks
  defdelegate item_final?(item), to: Item, as: :final?
  defdelegate subscribe_item_ended(id), to: Item, as: :subscribe_ended
  defdelegate unsubscribe_item_ended(id), to: Item, as: :unsubscribe_ended
  defdelegate validate_attachment_input(entries), to: Attachments, as: :validate_input
  defdelegate git_storage_backend(), to: GitStorage, as: :backend
  defdelegate runner_command_allowed(scope), to: Access
  defdelegate event_kinds(), to: Event, as: :kinds
  defdelegate subscribe_orders(), to: Events
  defdelegate attached_files(scope), to: Attachments
  defdelegate file_attachable?(scope, floor_id, sha256), to: Attachments

  defdelegate visible_orders(scope), to: Queries.Orders
  defdelegate order_roots(query), to: Queries.Orders
  defdelegate floor_has_orders?(floor_id), to: Queries.Orders

  defdelegate fetch_visible_item(scope, id), to: Queries.Items
  defdelegate list_troubled_items(scope, order_id, page), to: Queries.Items
  defdelegate item_state_counts(scope, order_id), to: Queries.Items
  defdelegate item_titles(scope, order_id, ids), to: Queries.Items

  defdelegate fetch_visible_ask(scope, id), to: Queries.Asks

  defdelegate list_addressed_open_asks(scope, order_id, page), to: Queries.Asks

  defdelegate addressed_open_ask_counts(scope, order_id), to: Queries.Asks

  defdelegate order_approval_waiting?(order_id), to: Queries.ApprovalRequests
  defdelegate approval_waiting_item_ids(item_ids), to: Queries.ApprovalRequests
  defdelegate approvals_waiting_by_order(scope), to: Queries.ApprovalRequests

  defdelegate latest_root_transition(), to: Queries.Events
  defdelegate root_push_back_detail(order), to: Queries.Events

  defdelegate subscribe_order_heartbeats(order_id), to: Queries.Heartbeats

  defdelegate authenticate_runner_token(token), to: Queries.RunnerTokens
  defdelegate refresh_runner_scope(scope), to: Queries.RunnerTokens

  defdelegate list_orders(scope, page), to: UseCases.Orders
  defdelegate get_order(scope, order_id), to: UseCases.Orders
  defdelegate get_order_snapshot(scope, order_id), to: UseCases.Orders
  defdelegate submit_order(scope, attrs), to: UseCases.Orders

  defdelegate list_items(scope, order_id, page), to: UseCases.Items
  defdelegate list_children(scope, parent_id, page), to: UseCases.Items
  defdelegate budget(scope, item_id), to: UseCases.Items
  defdelegate get_item(scope, item_id), to: UseCases.Items
  defdelegate create_child(scope, parent_id, attrs), to: UseCases.Items
  defdelegate act(scope, item_id, action, attrs), to: UseCases.Items
  defdelegate return_result(scope, attrs), to: UseCases.Items
  defdelegate report_spend(scope, item_id, attrs), to: UseCases.Items

  defdelegate subscribe_history(scope, order_id), to: UseCases.Events, as: :subscribe
  defdelegate list_events(scope, order_id, page), to: UseCases.Events
  defdelegate list_screen_events(scope, order_id, page), to: UseCases.Events

  defdelegate inbox_read_and_mark(scope, item_id), to: UseCases.Inboxes, as: :read_and_mark
  defdelegate inbox_subscribe(scope, item_id), to: UseCases.Inboxes, as: :subscribe
  defdelegate inbox_unsubscribe(scope, order_id), to: UseCases.Inboxes, as: :unsubscribe
  defdelegate inbox_wake_snapshot(scope, item_id), to: UseCases.Inboxes, as: :wake_snapshot
  defdelegate inbox_wake_changes(scope, order_id, inbox), to: UseCases.Inboxes, as: :wake_changes

  defdelegate list_asks(scope, order_id, page), to: UseCases.Asks
  defdelegate ask(scope, item_id, attrs), to: UseCases.Asks
  defdelegate answer_ask(scope, ask_id, attrs), to: UseCases.Asks

  defdelegate list_approval_requests(scope, page), to: UseCases.ApprovalRequests
  defdelegate get_approval_request(scope, id), to: UseCases.ApprovalRequests
  defdelegate answer_approval_request(scope, id, attrs), to: UseCases.ApprovalRequests
  defdelegate list_approval_signals(scope, order_id, page), to: UseCases.ApprovalRequests
  defdelegate needs_you_order_count(scope), to: UseCases.ApprovalRequests
  defdelegate raise_approval_request(scope, item_id, attrs), to: UseCases.ApprovalRequests

  defdelegate get_runner_approval_request(scope, item_id, id, params),
    to: UseCases.ApprovalRequests

  defdelegate close_approval_request(scope, item_id, id, attrs), to: UseCases.ApprovalRequests

  defdelegate record_approval_diagnostic(scope, item_id, request_id, attrs),
    to: UseCases.ApprovalRequests

  defdelegate get_approval_session(scope, item_id, params), to: UseCases.ApprovalSessions
  defdelegate claim_approval_session(scope, item_id, attrs), to: UseCases.ApprovalSessions
  defdelegate release_approval_session(scope, item_id, params), to: UseCases.ApprovalSessions
  defdelegate approval_wake_revision(scope, item_id), to: UseCases.ApprovalSessions

  defdelegate list_repositories(scope, order_id, page), to: UseCases.Repositories
  defdelegate access_repository(scope, order_id, name, service), to: UseCases.Repositories
  defdelegate create_repository(scope, item_id, attrs), to: UseCases.Repositories

  defdelegate authorize_repository_creation(scope, work_item_id),
    to: Evented.RepositoryAccess,
    as: :authorize_creation

  defdelegate authorize_repository_access(scope, action, work_order_id),
    to: Evented.RepositoryAccess,
    as: :authorize

  defdelegate record_repository_created(work_order, repository),
    to: Evented.RepositoryAccess,
    as: :record_created

  defdelegate notify_repository_created(work_order), to: Evented.RepositoryAccess, as: :notify

  defdelegate get_input_file(scope, item_id, sha256), to: UseCases.Attachments

  defdelegate list_runs(scope, floor_id, page), to: UseCases.Runs
  defdelegate report_actual(scope, id, attrs), to: UseCases.Runs
  defdelegate report_session(scope, id, attrs), to: UseCases.Runs
  defdelegate agent_bootstrap(scope, item_id), to: UseCases.Runs
  defdelegate agent_view(scope, item_id), to: UseCases.Runs
  defdelegate extension_for_runner(scope, item_id, identifier), to: UseCases.Runs
  defdelegate park_runner(scope, item_id), to: UseCases.Runs
  defdelegate clear_parked(scope, item_id), to: UseCases.Runs

  defdelegate report_heartbeat(scope, floor_id, attrs), to: UseCases.Heartbeats
  defdelegate report_runner_heartbeat(scope, item_id, attrs), to: UseCases.Heartbeats

  defdelegate append_transcript(scope, item_id, attrs), to: UseCases.Transcripts
  defdelegate read_transcript(scope, item_id, requested_attempt), to: UseCases.Transcripts

  defdelegate mint_runner_token(scope, item_id, attrs), to: UseCases.RunnerTokens
  defdelegate revoke_runner_token(scope, token), to: UseCases.RunnerTokens
end
