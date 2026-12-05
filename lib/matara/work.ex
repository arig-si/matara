defmodule Matara.Work do
  @moduledoc "Work Orders, their item trees, and the commands that change them."

  alias Matara.Work.{
    Access,
    Approvals,
    Ask,
    Attachments,
    GitStorage,
    Heartbeat,
    Item,
    Queries,
    Run,
    RunnerTokens,
    Transcripts,
    UseCases
  }

  defdelegate list_runs(scope, floor_id, page), to: Run, as: :list
  defdelegate report_actual(scope, id, attrs), to: Run
  defdelegate report_session(scope, id, attrs), to: Run
  defdelegate report_heartbeat(scope, floor_id, attrs), to: Heartbeat, as: :report
  defdelegate report_runner_heartbeat(scope, item_id, attrs), to: Heartbeat, as: :report_runner
  defdelegate subscribe_order_heartbeats(order_id), to: Heartbeat, as: :subscribe_order
  defdelegate append_transcript(scope, item_id, attrs), to: Transcripts, as: :append
  defdelegate read_transcript(scope, item_id, requested_attempt), to: Transcripts, as: :read
  defdelegate mint_runner_token(scope, item_id, attrs), to: RunnerTokens, as: :mint
  defdelegate authenticate_runner_token(token), to: RunnerTokens, as: :authenticate
  defdelegate refresh_runner_scope(scope), to: RunnerTokens, as: :refresh_scope
  defdelegate revoke_runner_token(scope, token), to: RunnerTokens, as: :revoke
  defdelegate list_approval_requests(scope, page), to: Approvals
  defdelegate get_approval_request(scope, id), to: Approvals
  defdelegate answer_approval_request(scope, id, attrs), to: Approvals
  defdelegate list_approval_signals(scope, order_id, page), to: Approvals
  defdelegate needs_you_order_count(scope), to: Approvals
  defdelegate get_approval_session(scope, item_id, params), to: Approvals, as: :get_session
  defdelegate claim_approval_session(scope, item_id, attrs), to: Approvals, as: :claim_session

  defdelegate release_approval_session(scope, item_id, params),
    to: Approvals,
    as: :release_session

  defdelegate raise_approval_request(scope, item_id, attrs), to: Approvals, as: :raise_request

  defdelegate get_runner_approval_request(scope, item_id, id, params),
    to: Approvals,
    as: :get_request

  defdelegate close_approval_request(scope, item_id, id, attrs), to: Approvals, as: :close_request

  defdelegate record_approval_diagnostic(scope, item_id, request_id, attrs),
    to: Approvals,
    as: :record_diagnostic

  defdelegate approval_wake_revision(scope, item_id), to: Approvals, as: :wake_revision
  defdelegate order_approval_waiting?(order_id), to: Approvals, as: :order_waiting?
  defdelegate approval_waiting_item_ids(item_ids), to: Approvals, as: :waiting_item_ids
  defdelegate approvals_waiting_by_order(scope), to: Approvals, as: :waiting_by_order
  defdelegate visible_orders(scope), to: Access, as: :orders
  defdelegate fetch_visible_item(scope, id), to: Access, as: :item
  defdelegate fetch_visible_ask(scope, id), to: Access, as: :ask
  defdelegate ask_recipient(ask), to: Ask, as: :recipient
  defdelegate ask_addressed_to?(ask, scope), to: Ask, as: :addressed_to?
  defdelegate addressed_open_asks_by_order(scope), to: Ask, as: :addressed_open_by_order
  defdelegate item_final?(item), to: Item, as: :final?
  defdelegate subscribe_item_ended(id), to: Item, as: :subscribe_ended
  defdelegate unsubscribe_item_ended(id), to: Item, as: :unsubscribe_ended
  defdelegate validate_attachment_input(entries), to: Attachments, as: :validate_input
  defdelegate git_storage_backend(), to: GitStorage, as: :backend
  defdelegate runner_command_allowed(scope), to: Access
  defdelegate attached_files(scope), to: Attachments
  defdelegate file_attachable?(scope, floor_id, sha256), to: Attachments

  defdelegate order_roots(query), to: Queries.Orders
  defdelegate floor_has_orders?(floor_id), to: Queries.Orders

  defdelegate list_troubled_items(scope, order_id, page), to: Queries.Items, as: :troubled_items
  defdelegate item_state_counts(scope, order_id), to: Queries.Items
  defdelegate item_titles(scope, order_id, ids), to: Queries.Items

  defdelegate list_addressed_open_asks(scope, order_id, page),
    to: Queries.Asks,
    as: :addressed_open_asks

  defdelegate addressed_open_ask_counts(scope, order_id), to: Queries.Asks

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

  defdelegate list_asks(scope, order_id, page), to: UseCases.Asks
  defdelegate ask(scope, item_id, attrs), to: UseCases.Asks
  defdelegate answer_ask(scope, ask_id, attrs), to: UseCases.Asks

  defdelegate list_repositories(scope, order_id, page), to: UseCases.Repositories
  defdelegate access_repository(scope, order_id, name, service), to: UseCases.Repositories
  defdelegate create_repository(scope, item_id, attrs), to: UseCases.Repositories

  defdelegate get_input_file(scope, item_id, sha256), to: UseCases.Attachments

  defdelegate agent_bootstrap(scope, item_id), to: UseCases.Runs
  defdelegate agent_view(scope, item_id), to: UseCases.Runs
  defdelegate extension_for_runner(scope, item_id, identifier), to: UseCases.Runs
  defdelegate park_runner(scope, item_id), to: UseCases.Runs
  defdelegate clear_parked(scope, item_id), to: UseCases.Runs
end
