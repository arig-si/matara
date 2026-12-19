defmodule Matara.Work do
  @moduledoc false

  @behaviour Bodyguard.Policy

  import Ecto.Query, only: [where: 2]

  alias Matara.Ids
  alias Matara.Page
  alias Matara.Repo
  alias Matara.Work.AttachmentInput
  alias Matara.Work.Policy
  alias Matara.Work.Queries
  alias Matara.Work.UseCases
  alias Matara.Work.Views
  alias Matara.Work.WorkItemState

  defdelegate authorize(action, scope, params), to: Policy
  defdelegate worker?(item, scope), to: Policy

  defdelegate get_worker_view(scope, work_item_id), to: UseCases.WorkerViews
  defdelegate get_worker_wake(scope, work_item_id), to: UseCases.WorkerViews

  def work_item_states(work_item_ids),
    do: work_item_ids |> Queries.WorkItemStates.states() |> Repo.all() |> Map.new()

  def ended_work_items(work_item_ids),
    do: work_item_ids |> Queries.WorkItemStates.ended() |> Repo.all() |> Map.new()

  defdelegate work_item_ended_by(event), to: UseCases.WorkItems, as: :ended_by

  def work_items_on_floor(floor_id, work_item_ids),
    do: floor_id |> Queries.WorkItemStates.on_floor(work_item_ids) |> Repo.all() |> Map.new()

  def list_work_item_states_on_floor(floor_id, including, page) do
    floor_id
    |> Queries.WorkItemStates.list_on_floor(including)
    |> Page.paginate(:id, page, & &1, Ids.work_item_id_format())
  end

  def customer_work_order_ids(scope, work_order_ids),
    do: scope |> Queries.WorkOrders.customer_work_order_ids(work_order_ids) |> Repo.all()

  defdelegate get_work_order!(scope, id, opts \\ []), to: UseCases.WorkOrders

  defdelegate list_work_orders(scope, page), to: UseCases.WorkOrders
  defdelegate list_screen_work_orders(scope, limit), to: UseCases.WorkOrders
  defdelegate list_screen_work_orders(scope, limit, other_waits), to: UseCases.WorkOrders
  defdelegate floor_work_order_stats(scope, floor_ids), to: UseCases.WorkOrders

  def floor_has_work_orders?(floor_id),
    do: floor_id |> Queries.WorkOrders.on_floor() |> Repo.exists?()

  defdelegate subscribe_work_orders, to: UseCases.WorkOrders
  defdelegate root_push_back(work_order_id), to: UseCases.WorkOrders
  defdelegate get_work_order_history!(scope, id), to: UseCases.WorkOrders
  defdelegate list_history(scope, work_order_id, page), to: UseCases.WorkOrders
  defdelegate list_history(scope, work_order_id, page, other), to: UseCases.WorkOrders
  defdelegate history_kinds, to: UseCases.WorkOrders
  defdelegate subscribe_history(scope, work_order_id), to: UseCases.WorkOrders
  defdelegate unsubscribe_history(work_order_id), to: UseCases.WorkOrders

  defdelegate get_work_item!(scope, id), to: UseCases.WorkItems
  defdelegate list_work_items(scope, work_order_id, page), to: UseCases.WorkItems
  defdelegate list_children(scope, parent_id, page), to: UseCases.WorkItems
  defdelegate get_budget(scope, work_item_id), to: UseCases.WorkItems
  defdelegate list_troubled_work_items(scope, work_order_id, page), to: UseCases.WorkItems

  defdelegate list_troubled_work_items(scope, work_order_id, page, other_troubled_ids),
    to: UseCases.WorkItems

  defdelegate list_asks(scope, work_order_id, page), to: UseCases.Asks
  defdelegate list_addressed_open_asks(scope, work_order_id, page), to: UseCases.Asks
  defdelegate ask_recipient_name(ask), to: UseCases.Asks
  defdelegate ask_addressed_to?(ask, scope), to: Policy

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
  defdelegate report_spend(scope, work_item_id, attrs, opts \\ []), to: UseCases.WorkItems
  defdelegate assign_worker(scope, work_item_id, worker), to: UseCases.WorkItems
  defdelegate raise_blocker(scope, work_item_id, attrs), to: UseCases.WorkItems
  defdelegate clear_blocker(scope, work_item_id, blocker_id, attrs), to: UseCases.WorkItems
  defdelegate get_blocker(scope, work_item_id, blocker_id), to: UseCases.WorkItems
  defdelegate await_blockers(work_order_id, version), to: UseCases.Subscriptions
  defdelegate change_budget(scope, work_item_id, attrs, opts \\ []), to: UseCases.WorkItems
  defdelegate act(scope, work_item_id, action, attrs), to: UseCases.WorkItems
  defdelegate acted_work_item(work_item_id), to: UseCases.WorkItems

  defdelegate list_unread_entries(scope, work_item_id), to: UseCases.Inbox
  defdelegate mark_entries_read(scope, work_item_id, position), to: UseCases.Inbox
  defdelegate read_inbox(scope, work_item_id), to: UseCases.Inbox
  defdelegate subscribe_inbox(scope, work_item_id), to: UseCases.Inbox
  defdelegate unsubscribe_inbox(work_item_id), to: UseCases.Inbox
  defdelegate subscribe_work_item_ended(work_item_id), to: UseCases.Inbox
  defdelegate unsubscribe_work_item_ended(work_item_id), to: UseCases.Inbox
  defdelegate work_item_ended?(item), to: WorkItemState, as: :ended?

  defdelegate post_ask(scope, work_item_id, attrs), to: UseCases.Asks
  defdelegate post_answer(scope, ask_id, attrs), to: UseCases.Asks
  defdelegate answer_ask(scope, ask_id, attrs, opts \\ []), to: UseCases.Asks

  defdelegate get_input_file(scope, work_item_id, sha256), to: UseCases.Attachments
  defdelegate attached_files(scope), to: Queries.Attachments
  defdelegate await_attachments(work_order_id, version), to: UseCases.Subscriptions
  defdelegate validate_attachment_input(entries), to: AttachmentInput, as: :validate_input

  defdelegate authorize_repository_creation(scope, work_item_id), to: UseCases.Repositories

  defdelegate authorize_repository_access(scope, action, work_order_id),
    to: UseCases.Repositories

  defdelegate record_repository_created(work_order, repository), to: UseCases.Repositories
  defdelegate notify_repository_created(work_order), to: UseCases.Repositories

  defdelegate parse_work_item_id(id), to: Ids
  defdelegate parse_work_order_id(id), to: Ids
  defdelegate work_item_prefix, to: Ids
  defdelegate work_order_prefix, to: Ids
  defdelegate blocker_prefix, to: Ids
  defdelegate new_blocker_id, to: Ids
  defdelegate work_item_id_format, to: Ids
  defdelegate ended_work_item_states, to: WorkItemState, as: :ended_strings

  def blocker_raised?(id), do: Views.Blocker |> where(id: ^id) |> Repo.exists?()
  def find_work_item(work_item_id), do: Repo.fetch(Views.WorkItem, work_item_id)
  def fetch_work_order(work_order_id), do: Repo.fetch(Views.WorkOrder, work_order_id)

  defdelegate partition_name, to: Matara.Work.Partition, as: :name
  defdelegate decode_event(recorded_event), to: Matara.Work.Codec, as: :decode
  defdelegate parse_ask_id(id), to: Ids
end
