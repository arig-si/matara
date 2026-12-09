defmodule Matara.Work.UseCases.WorkItems do
  @moduledoc """
  The commands on a Work Item, and the inbox of its runner. Who may give one
  is decided from the parts of the Work Item that never change after it is
  created.

  A Work Item's supplier is the runner of the Work Item itself on its Station.
  Its customer is the runner of its parent Work Item on the customer Station,
  or, for a root Work Item, a member.

  A person reads every Work Item, a runner its own, and a runtime none. A
  caller who asks for one Work Item it may not read is refused, and its lists
  hold only what it may read. The Work Items of a Work Order are listed by who
  may read the Work Order, as `Matara.Work.UseCases.WorkOrders` decides.

  Who may give a command is checked before the Work Item's Revision is read.

  The supplier commits, pushes back, returns, creates a child, reports spend
  and reads its inbox. The customer amends, accepts, rejects, cancels, changes
  the budget, where a runner may only add to it, and changes the profile.
  """

  import Ecto.Query
  import Matara.Access.Scope, only: [is_member: 1]

  alias Matara.{Floors, Input, Page, Repo, Repositories, Revisions}
  alias Matara.Access.Scope
  alias Matara.Work.{Ids, InboxWording, Projections, Text, Views}
  alias Matara.Work.{Queries, UseCases, WorkOrder}
  alias Matara.Work.Events.Attachment
  alias Matara.Work.WorkOrder.Params

  @inbox_batch 100

  @supplier_actions [:commit, :push_back, :return, :create_child, :report_spend, :read_inbox]
  @customer_actions [:amend, :accept, :reject, :cancel, :change_budget, :change_profile]
  @verbs %{
    commit: "commit",
    push_back: "push back",
    return: "return",
    create_child: "create a child Work Item under",
    report_spend: "report spend on",
    read_inbox: "read the inbox of",
    amend: "amend",
    accept: "accept",
    reject: "reject",
    cancel: "cancel",
    change_budget: "change the budget of",
    change_profile: "change the profile of"
  }

  @reads [
    :get_work_item,
    :list_work_items,
    :list_children,
    :get_budget,
    :list_troubled_work_items
  ]
  @item_reads %{
    get_work_item: "read",
    list_children: "list the children of",
    get_budget: "read the budget of"
  }

  @actions %{
    "commit" => {__MODULE__, :commit_work_item},
    "push_back" => {__MODULE__, :push_back_work_item},
    "amend" => {__MODULE__, :amend_work_item},
    "return" => {__MODULE__, :return_work_item},
    "accept" => {__MODULE__, :accept_work_item},
    "reject" => {__MODULE__, :reject_work_item},
    "cancel" => {__MODULE__, :cancel_work_item},
    "change_budget" => {__MODULE__, :change_budget},
    "change_profile" => {__MODULE__, :change_profile},
    "retry" => {UseCases.Runners, :retry_runner}
  }

  def get_work_item(scope, id) do
    with {:ok, item} <- authorize_read(scope, :get_work_item, id) do
      item = Repo.preload(item, Queries.WorkItems.preloads())

      if scope.kind == :runner,
        do: {:ok, Queries.WorkItems.with_allocation(item)},
        else: {:ok, item}
    end
  end

  def list_work_items(scope, work_order_id, page) do
    with :ok <- authorize(scope, :list_work_items),
         {:ok, %{id: id}} <-
           UseCases.WorkOrders.authorize_work_order(scope, :list_work_items, work_order_id) do
      scope
      |> Queries.WorkItems.readable()
      |> where([item], item.work_order_id == ^id)
      |> paginate_work_items(page)
    end
  end

  def list_children(scope, parent_id, page) do
    with {:ok, parent} <- authorize_read(scope, :list_children, parent_id),
         do: parent.id |> Queries.WorkItems.children() |> paginate_work_items(page)
  end

  def get_budget(scope, work_item_id) do
    with {:ok, item} <- authorize_read(scope, :get_budget, work_item_id),
         do: {:ok, Queries.WorkItems.budget(item)}
  end

  def list_troubled_work_items(scope, work_order_id, page) do
    with :ok <- authorize(scope, :list_troubled_work_items),
         {:ok, %{id: id}} <-
           UseCases.WorkOrders.authorize_work_order(
             scope,
             :list_troubled_work_items,
             work_order_id
           ),
         {:ok, page} <-
           scope
           |> Queries.WorkItems.troubled(id)
           |> Page.paginate(:id, page, & &1, Ids.work_item_id_format()) do
      {:ok, %{page | next_after: page.next_after && to_string(page.next_after)}}
    end
  end

  def commit_work_item(scope, work_item_id, attrs, opts \\ []) do
    with {:ok, params} <- Params.commit_work_item(attrs),
         {:ok, params} <- authorize_work_item(scope, :commit, work_item_id, params) do
      {params, texts} = Text.refer(params, params.work_order_id, [:understanding])
      append(params.work_order_id, &WorkOrder.commit_work_item(&1, params), texts, opts)
    end
  end

  def push_back_work_item(scope, work_item_id, attrs, opts \\ []) do
    with {:ok, params} <- Params.push_back_work_item(attrs),
         {:ok, params} <- authorize_work_item(scope, :push_back, work_item_id, params) do
      {params, texts} = Text.refer(params, params.work_order_id, [:reasons])
      append(params.work_order_id, &WorkOrder.push_back_work_item(&1, params), texts, opts)
    end
  end

  def amend_work_item(scope, work_item_id, attrs, opts \\ []) do
    with {:ok, params} <- Params.amend_work_item(attrs),
         {:ok, params} <- authorize_work_item(scope, :amend, work_item_id, params) do
      {params, texts} =
        params
        |> Map.put(:amended_by_user_id, user_id(scope))
        |> Text.refer(params.work_order_id, [:reply, :request, :acceptance])

      append(params.work_order_id, &WorkOrder.amend_work_item(&1, params), texts, opts)
    end
  end

  def return_work_item(scope, work_item_id, attrs, opts \\ []) do
    with {:ok, params} <- Params.return_work_item(attrs),
         {:ok, params} <- authorize_work_item(scope, :return, work_item_id, params),
         {:ok, attachments} <- UseCases.Attachments.references(attachment_entries(attrs)) do
      with_bundles(params, fn bundles ->
        {params, texts} =
          params
          |> Map.merge(%{attachments: attachments, bundles: bundles})
          |> Text.refer(params.work_order_id, [:result])

        append(params.work_order_id, &WorkOrder.return_work_item(&1, params), texts, opts)
      end)
    end
  end

  def accept_work_item(scope, work_item_id, attrs, opts \\ []) do
    with {:ok, params} <- Params.accept_work_item(attrs),
         {:ok, params} <- authorize_work_item(scope, :accept, work_item_id, params) do
      params = Map.put(params, :accepted_by_user_id, user_id(scope))
      append(params.work_order_id, &WorkOrder.accept_work_item(&1, params), %{}, opts)
    end
  end

  def reject_work_item(scope, work_item_id, attrs, opts \\ []) do
    with {:ok, params} <- Params.reject_work_item(attrs),
         {:ok, params} <- authorize_work_item(scope, :reject, work_item_id, params) do
      {params, texts} =
        params
        |> Map.put(:rejected_by_user_id, user_id(scope))
        |> Text.refer(params.work_order_id, [:reason])

      append(params.work_order_id, &WorkOrder.reject_work_item(&1, params), texts, opts)
    end
  end

  def cancel_work_item(scope, work_item_id, attrs, opts \\ []) do
    with {:ok, params} <- Params.cancel_work_item(attrs),
         {:ok, params} <- authorize_work_item(scope, :cancel, work_item_id, params) do
      {params, texts} =
        params
        |> Map.put(:cancelled_by_user_id, user_id(scope))
        |> Text.refer(params.work_order_id, [:reason])

      append(params.work_order_id, &WorkOrder.cancel_work_item(&1, params), texts, opts)
    end
  end

  def create_child(scope, parent_id, attrs) do
    with {:ok, work_order} <- create_child_work_item(scope, parent_id, attrs),
         {:ok, parent_id} <- Ids.parse_work_item_id(parent_id) do
      child_id = List.last(work_order.work_items[parent_id].child_ids)
      {:ok, Views.WorkItem |> Repo.get!(child_id) |> Repo.preload(Queries.WorkItems.preloads())}
    end
  end

  def create_child_work_item(scope, parent_id, attrs, opts \\ []) do
    with {:ok, params} <- Params.create_child_work_item(attrs),
         {:ok, parent, revision} <- authorize_with_revision(scope, :create_child, parent_id),
         {:ok, attachments} <- UseCases.Attachments.references(attachment_entries(attrs)),
         {:ok, station_id} <-
           Revisions.find_station_id_for_handoff(revision.id, parent.station_id, target(params)),
         {:ok, profile} <- Revisions.select_profile(revision.id, station_id, params.profile) do
      {params, texts} =
        params
        |> Map.drop([:supplier, :supplying_station_id])
        |> Map.merge(%{
          work_item_id: parent.id,
          work_order_id: parent.work_order_id,
          child_work_item_id: Ids.new_work_item_id(),
          station_id: station_id,
          profile: profile,
          attachments: attachments
        })
        |> Text.refer(parent.work_order_id, [:request, :acceptance])

      append(parent.work_order_id, &WorkOrder.create_child_work_item(&1, params), texts, opts)
    end
  end

  def change_profile(scope, work_item_id, attrs, opts \\ []) do
    with {:ok, %{profile: name}} <- Params.change_profile(attrs),
         {:ok, item, revision} <- authorize_with_revision(scope, :change_profile, work_item_id),
         {:ok, profile} <- Revisions.select_profile(revision.id, item.station_id, name) do
      params = %{work_item_id: item.id, profile: profile, changed_by_user_id: user_id(scope)}
      append(item.work_order_id, &WorkOrder.change_profile(&1, params), %{}, opts)
    end
  end

  def report_spend(scope, work_item_id, attrs, opts \\ []) do
    with {:ok, params} <- Params.report_spend(attrs),
         {:ok, params} <- authorize_work_item(scope, :report_spend, work_item_id, params),
         do: append(params.work_order_id, &WorkOrder.report_spend(&1, params), %{}, opts)
  end

  def change_budget(scope, work_item_id, attrs, opts \\ []) do
    with {:ok, params} <- Params.change_budget(attrs),
         {:ok, params} <- authorize_work_item(scope, :change_budget, work_item_id, params),
         :ok <- check_budget_change(scope, params.delta_nano) do
      params = Map.put(params, :changed_by_user_id, user_id(scope))
      append(params.work_order_id, &WorkOrder.change_budget(&1, params), %{}, opts)
    end
  end

  def act(scope, work_item_id, action, attrs) when is_map_key(@actions, action) do
    {module, function} = @actions[action]

    with {:ok, _state} <- apply(module, function, [scope, work_item_id, attrs]),
         {:ok, id} <- Ids.parse_work_item_id(work_item_id),
         do: {:ok, Views.WorkItem |> Repo.get!(id) |> Repo.preload(Queries.WorkItems.preloads())}
  end

  def act(_scope, _work_item_id, _action, _attrs), do: {:error, :conflict}

  def list_unread_entries(scope, work_item_id) do
    with {:ok, id} <- authorize_inbox(scope, work_item_id) do
      unread =
        from entry in Views.WorkItemInboxEntry,
          join: inbox in Views.WorkItemInbox,
          on: inbox.id == entry.work_item_id,
          where: entry.work_item_id == ^id and entry.position > inbox.read_up_to

      entries =
        Repo.all(
          from entry in unread,
            order_by: entry.position,
            limit: @inbox_batch,
            select: %{position: entry.position, text: entry.text}
        )

      pending = Repo.aggregate(unread, :count) - length(entries)
      {:ok, %{entries: entries, pending: pending}}
    end
  end

  def mark_entries_read(scope, work_item_id, position) do
    with {:ok, position} <- parse_position(position),
         {:ok, id} <- authorize_inbox(scope, work_item_id) do
      newest =
        Repo.one(
          from entry in Views.WorkItemInboxEntry,
            where: entry.work_item_id == ^id,
            select: coalesce(max(entry.position), 0)
        )

      read_up_to =
        from(inbox in Views.WorkItemInbox,
          where: inbox.id == ^id,
          select: inbox.read_up_to,
          update: [
            set: [
              read_up_to:
                fragment(
                  "GREATEST(?, ?)",
                  inbox.read_up_to,
                  type(^min(position, newest), :integer)
                )
            ]
          ]
        )
        |> Repo.update_all([])
        |> case do
          {1, [read_up_to]} -> read_up_to
          {0, []} -> 0
        end

      {:ok, read_up_to}
    end
  end

  def read_inbox(scope, work_item_id) do
    with {:ok, %{entries: entries, pending: pending}} <- list_unread_entries(scope, work_item_id),
         {:ok, _read_up_to} <- mark_read(scope, work_item_id, List.last(entries)),
         do: {:ok, %{entries: entries, pending: pending, text: InboxWording.batch(entries)}}
  end

  def subscribe_inbox(scope, work_item_id) do
    with {:ok, id} <- authorize_inbox(scope, work_item_id),
         do: Phoenix.PubSub.subscribe(Matara.PubSub, Projections.Inbox.topic(id))
  end

  def unsubscribe_inbox(work_item_id),
    do: Phoenix.PubSub.unsubscribe(Matara.PubSub, Projections.Inbox.topic(work_item_id))

  def reader?(_item, %Scope{kind: :person}), do: true
  def reader?(item, %Scope{kind: :runner} = scope), do: scope.subject_id == to_string(item.id)
  def reader?(_item, _scope), do: false

  def supplier?(item, %Scope{kind: :runner} = scope),
    do: scope.subject_id == to_string(item.id) and scope.station_id == item.station_id

  def supplier?(_item, _scope), do: false

  def customer?(%{parent_id: nil}, scope) when is_member(scope), do: true

  def customer?(%{parent_id: parent_id} = item, %Scope{kind: :runner} = scope)
      when not is_nil(parent_id),
      do:
        scope.subject_id == to_string(parent_id) and scope.station_id == item.customer_station_id

  def customer?(_item, _scope), do: false

  def user_id(%Scope{kind: :person, subject_id: id}), do: id
  def user_id(_scope), do: nil

  defp append(id, action, texts, opts), do: UseCases.WorkOrders.append(id, action, texts, opts)

  defp paginate_work_items(query, page) do
    with {:ok, page} <- Page.paginate(query, :id, page, & &1, Ids.work_item_id_format()) do
      {:ok,
       %{
         page
         | data: Repo.preload(page.data, Queries.WorkItems.preloads()),
           next_after: page.next_after && to_string(page.next_after)
       }}
    end
  end

  defp mark_read(_scope, _work_item_id, nil), do: {:ok, nil}

  defp mark_read(scope, work_item_id, last),
    do: mark_entries_read(scope, work_item_id, last.position)

  defp authorize_inbox(scope, work_item_id) do
    with {:ok, found} <- Queries.WorkItems.find_item(work_item_id),
         :ok <- authorize(scope, :read_inbox, found),
         do: {:ok, found.id}
  end

  defp parse_position(position) when is_integer(position) and position >= 0, do: {:ok, position}
  defp parse_position(_position), do: Input.invalid_input(:position, "must be a position")

  defp authorize_read(scope, action, work_item_id) do
    with :ok <- authorize(scope, action),
         {:ok, item} <- Queries.WorkItems.fetch(work_item_id),
         :ok <- authorize(scope, action, item),
         do: {:ok, item}
  end

  defp authorize_with_revision(scope, action, work_item_id) do
    with {:ok, item} <- Queries.WorkItems.find_item(work_item_id),
         :ok <- authorize(scope, action, item),
         {:ok, revision} <- Revisions.get_revision(scope, item.revision_id),
         do: {:ok, item, revision}
  end

  defp authorize_work_item(scope, action, work_item_id, params) do
    with {:ok, found, revision} <- authorize_with_revision(scope, action, work_item_id) do
      {:ok,
       Map.merge(params, %{
         work_item_id: found.id,
         work_order_id: found.work_order_id,
         handoff_rounds: revision.handoff_rounds
       })}
    end
  end

  defp with_bundles(%{work_order_id: id, work_item_id: item_id}, return) do
    floor_id =
      Repo.one(
        from work_order in Views.WorkOrder,
          join: root in Views.WorkItem,
          on: root.id == work_order.root_work_item_id,
          where: work_order.id == ^id and root.id == ^item_id and root.state == "in_work",
          select: work_order.floor_id
      )

    if floor_id,
      do:
        Repositories.with_deliverable_bundles(
          to_string(id),
          &return_bundles(floor_id, &1, return)
        ),
      else: return.([])
  end

  defp return_bundles(floor_id, batch, return) do
    with {:ok, files} <- Repo.transact(fn -> Floors.record_files(floor_id, batch) end) do
      return.(
        for {%{name: name}, file} <- files,
            do: %Attachment{label: name <> ".bundle", file_sha256: file.sha256}
      )
    end
  end

  defp attachment_entries(attrs), do: Map.get(attrs, "attachments", [])

  defp target(%{supplier: name}) when is_binary(name), do: {:name, name}
  defp target(%{supplying_station_id: id}), do: {:id, id}

  defp check_budget_change(%Scope{kind: :runner}, delta) when delta <= 0,
    do: {:error, {:rule, "A Station can only add budget to a child item."}}

  defp check_budget_change(_scope, _delta), do: :ok

  defp authorize(%Scope{kind: kind}, action) when kind in [:person, :runner] and action in @reads,
    do: :ok

  defp authorize(_scope, action) when action in @reads, do: {:error, :forbidden}

  defp authorize(scope, action, item) when is_map_key(@item_reads, action) do
    if reader?(item, scope),
      do: :ok,
      else:
        forbidden(
          "Only a person or the runner of Work Item #{item.id} can #{@item_reads[action]} it."
        )
  end

  defp authorize(scope, action, item) when action in @supplier_actions do
    if supplier?(item, scope),
      do: :ok,
      else: forbidden("Only the supplier of Work Item #{item.id} can #{@verbs[action]} it.")
  end

  defp authorize(scope, action, item) when action in @customer_actions do
    if customer?(item, scope),
      do: :ok,
      else: forbidden("Only the customer of Work Item #{item.id} can #{@verbs[action]} it.")
  end

  defp forbidden(message), do: {:error, {:forbidden, message}}
end
