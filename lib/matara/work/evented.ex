defmodule Matara.Work.Evented do
  @moduledoc false

  import Ecto.Query

  alias Matara.{Accounts, EventStore, Floors, Input, Page, Repo, Repositories, Revisions}
  alias Matara.Access.Scope
  alias Matara.EventStore.Aggregate

  alias Matara.Work.Evented.{
    ApprovalRequest,
    Approvals,
    Asks,
    Attachments,
    Codec,
    History,
    InboxProjection,
    InboxWording,
    Partition,
    RepositoryAccess,
    RunnerReport,
    Runners,
    RunnerView,
    RunnerStream,
    RunnerTokens,
    Text,
    Transcripts,
    WorkItems,
    WorkOrdersScreen
  }

  alias Matara.Work.{Ids, Policy, Runner, Views, WorkOrder}
  alias Matara.Work.Events.Attachment
  alias Matara.Work.WorkOrder.Params

  @inbox_batch 100

  def get_work_order(scope, id) do
    with {:ok, id} <- Ids.parse_work_order_id(id),
         %Views.WorkOrder{} = work_order <-
           scope
           |> fetchable_work_orders()
           |> with_root()
           |> where([o], o.id == ^id)
           |> Repo.one() do
      {:ok, work_order}
    else
      _ -> {:error, :not_found}
    end
  end

  def list_work_orders(scope, page) do
    with {:ok, filters} <-
           Input.parse_input(page, [floor_id: :id, order: ~w(asc desc)], [:floor_id, :order]),
         {:ok, page} <-
           scope
           |> listable_work_orders()
           |> with_root()
           |> where_floor(filters[:floor_id])
           |> Page.paginate(:id, page, & &1, Ids.work_order_id_format(), direction(filters)) do
      {:ok, %{page | next_after: page.next_after && to_string(page.next_after)}}
    end
  end

  def list_asks(scope, work_order_id, page) do
    with {:ok, id} <- visible_work_order_id(scope, work_order_id),
         {:ok, filters} <-
           Input.parse_input(
             page,
             [state: ~w(open answered closed), addressed_to: ["me"]],
             [:state, :addressed_to]
           ),
         {:ok, page} <-
           scope
           |> listable_asks()
           |> where([ask], ask.work_order_id == ^id)
           |> where_ask_state(filters[:state])
           |> where_addressed(filters[:addressed_to], scope)
           |> preload([:text, :answer_text])
           |> Page.paginate(:id, page, & &1, Ids.ask_id_format()) do
      {:ok, %{page | next_after: page.next_after && to_string(page.next_after)}}
    end
  end

  defp where_ask_state(query, nil), do: query
  defp where_ask_state(query, state), do: where(query, [ask], ask.state == ^state)

  defp where_addressed(query, nil, _scope), do: query
  defp where_addressed(query, "me", scope), do: Asks.addressed(query, scope)

  defdelegate get_ask(scope, id), to: Asks, as: :get
  defdelegate ask_recipient(ask), to: Asks, as: :recipient
  defdelegate ask_recipient_name(ask), to: Asks, as: :recipient_name
  defdelegate ask_addressed_to?(ask, scope), to: Asks, as: :addressed_to?
  defdelegate open_asks_by_work_order(scope), to: Asks, as: :open_addressed_by_work_order

  def list_addressed_open_asks(scope, work_order_id, page) do
    with {:ok, id} <- visible_work_order_id(scope, work_order_id),
         do: Asks.list_open_addressed(scope, id, page)
  end

  def addressed_open_ask_counts(scope, work_order_id) do
    with {:ok, id} <- visible_work_order_id(scope, work_order_id),
         do: {:ok, Asks.open_addressed_counts(scope, id)}
  end

  defdelegate waiting_approvals_by_work_order(scope), to: Approvals, as: :waiting_by_work_order

  def list_waiting_approval_requests(scope, work_order_id, page) do
    with {:ok, id} <- visible_work_order_id(scope, work_order_id) do
      from(request in waiting_requests(answerable_requests(scope)),
        join: item in Views.WorkItem,
        on: item.id == request.work_item_id,
        join: station in ^Revisions.stations(),
        on: station.id == item.station_id,
        where: request.work_order_id == ^id,
        select: %{
          id: request.id,
          work_item_id: request.work_item_id,
          station_id: station.id,
          station_name: station.name,
          tool_name: request.tool_name,
          title: request.title,
          state: request.state,
          raised_at: request.raised_at
        }
      )
      |> Page.paginate(:id, page, & &1)
    end
  end

  def work_order_approval_waiting?(work_order_id),
    do: Repo.exists?(where(waiting_requests(), [r], r.work_order_id == ^work_order_id))

  def approval_waiting_work_item_ids(work_item_ids) do
    from(request in waiting_requests(),
      where: request.work_item_id in ^work_item_ids,
      distinct: true,
      select: request.work_item_id
    )
    |> Repo.all()
    |> MapSet.new()
  end

  def needs_you_work_order_count(%Scope{kind: :person} = scope) do
    asks = select(Asks.open_addressed(scope), [ask], %{work_order_id: ask.work_order_id})

    approvals =
      scope
      |> answerable_requests()
      |> waiting_requests()
      |> select([request], %{work_order_id: request.work_order_id})

    Repo.one(from work_order in subquery(union(asks, ^approvals)), select: count())
  end

  def needs_you_work_order_count(_scope), do: 0

  defdelegate list_screen_work_orders(scope, limit), to: WorkOrdersScreen, as: :list

  defp waiting_requests(query \\ ApprovalRequest),
    do: where(query, [request], request.state == "waiting")

  def root_push_back(work_order_id) do
    from(entry in Views.WorkOrderHistoryEntry,
      join: work_order in Views.WorkOrder,
      on:
        work_order.id == entry.work_order_id and
          work_order.root_work_item_id == entry.work_item_id,
      where: work_order.id == ^work_order_id and entry.kind == "pushed_back",
      order_by: [desc: entry.seq],
      limit: 1
    )
    |> Repo.all()
    |> History.put_texts()
    |> case do
      [entry] ->
        %{
          reasons: entry.texts["reasons"],
          round: entry.detail["round"],
          rounds: entry.detail["rounds"]
        }

      [] ->
        nil
    end
  end

  def floor_has_work_orders?(floor_id),
    do: Repo.exists?(from work_order in Views.WorkOrder, where: work_order.floor_id == ^floor_id)

  def subscribe_work_orders,
    do: Phoenix.PubSub.subscribe(Matara.PubSub, History.work_orders_topic())

  defdelegate get_work_item(scope, id), to: WorkItems, as: :get

  def list_work_items(scope, work_order_id, page) do
    with {:ok, id} <- visible_work_order_id(scope, work_order_id) do
      scope
      |> WorkItems.readable()
      |> where([item], item.work_order_id == ^id)
      |> paginate_work_items(page)
    end
  end

  def list_children(scope, parent_id, page) do
    with {:ok, parent} <- WorkItems.fetch(scope, parent_id),
         do: parent.id |> WorkItems.children() |> paginate_work_items(page)
  end

  def get_budget(scope, work_item_id) do
    with {:ok, item} <- WorkItems.fetch(scope, work_item_id), do: {:ok, WorkItems.budget(item)}
  end

  def work_item_titles(scope, work_order_id, ids) do
    with {:ok, id} <- visible_work_order_id(scope, work_order_id),
         do: {:ok, WorkItems.titles(scope, id, ids)}
  end

  def count_work_items(scope, work_order_id) do
    with {:ok, id} <- visible_work_order_id(scope, work_order_id),
         do: {:ok, WorkItems.counts(scope, id)}
  end

  def list_troubled_work_items(scope, work_order_id, page) do
    with {:ok, id} <- visible_work_order_id(scope, work_order_id) do
      with {:ok, page} <-
             scope
             |> WorkItems.troubled(id)
             |> Page.paginate(:id, page, & &1, Ids.work_item_id_format()) do
        {:ok, %{page | next_after: page.next_after && to_string(page.next_after)}}
      end
    end
  end

  defp paginate_work_items(query, page) do
    with {:ok, page} <- Page.paginate(query, :id, page, & &1, Ids.work_item_id_format()) do
      {:ok,
       %{
         page
         | data: Repo.preload(page.data, WorkItems.preloads()),
           next_after: page.next_after && to_string(page.next_after)
       }}
    end
  end

  defp listable_asks(%Scope{kind: :runner, subject_id: item_id}) do
    case Ids.parse_work_item_id(item_id) do
      {:ok, item_id} ->
        from ask in Views.Ask,
          where: ask.work_item_id == ^item_id or ask.asked_to_work_item_id == ^item_id

      :error ->
        from(ask in Views.Ask, where: false)
    end
  end

  defp listable_asks(_scope), do: Views.Ask

  def list_history(scope, work_order_id, page) do
    with {:ok, id} <- visible_work_order_id(scope, work_order_id),
         {:ok, filters} <- Input.parse_input(page, [order: ~w(asc desc)], [:order]),
         {:ok, query} <- history_kinds(readable_history(scope), page["kind"]),
         {:ok, page} <-
           query
           |> where([entry], entry.work_order_id == ^id)
           |> Page.paginate_by_seq(page, direction(filters), & &1) do
      {:ok, %{page | data: History.put_texts(page.data)}}
    end
  end

  defp readable_history(%Scope{kind: :runner, subject_id: item_id}) do
    case Ids.parse_work_item_id(item_id) do
      {:ok, item_id} ->
        from entry in Views.WorkOrderHistoryEntry, where: entry.work_item_id == ^item_id

      :error ->
        from(entry in Views.WorkOrderHistoryEntry, where: false)
    end
  end

  defp readable_history(_scope), do: Views.WorkOrderHistoryEntry

  defp history_kinds(query, nil), do: {:ok, query}

  defp history_kinds(query, kinds) do
    kinds = if is_binary(kinds), do: String.split(kinds, ","), else: List.wrap(kinds)

    if kinds != [] and Enum.all?(kinds, &(&1 in History.kinds())),
      do: {:ok, where(query, [entry], entry.kind in ^kinds)},
      else: Input.invalid_input(:kind, "must contain History kinds")
  end

  def subscribe_history(scope, work_order_id) do
    with {:ok, id} <- visible_work_order_id(scope, work_order_id),
         do: Phoenix.PubSub.subscribe(Matara.PubSub, History.topic(id))
  end

  def unsubscribe_history(work_order_id),
    do: Phoenix.PubSub.unsubscribe(Matara.PubSub, History.topic(work_order_id))

  defp visible_work_order_id(scope, id) do
    with {:ok, id} <- Ids.parse_work_order_id(id),
         id when not is_nil(id) <-
           Repo.one(
             from work_order in fetchable_work_orders(scope),
               where: work_order.id == ^id,
               select: work_order.id
           ) do
      {:ok, id}
    else
      _ -> {:error, :not_found}
    end
  end

  defp direction(%{order: "desc"}), do: :desc
  defp direction(_filters), do: :asc

  defp fetchable_work_orders(%Scope{kind: :runner, subject_id: item_id}) do
    case Ids.parse_work_item_id(item_id) do
      {:ok, item_id} ->
        own = from item in Views.WorkItem, where: item.id == ^item_id, select: item.work_order_id
        from work_order in Views.WorkOrder, where: work_order.id in subquery(own)

      :error ->
        none()
    end
  end

  defp fetchable_work_orders(scope), do: listable_work_orders(scope)

  defp listable_work_orders(%Scope{kind: :person}), do: Views.WorkOrder

  defp listable_work_orders(%Scope{kind: :runner, subject_id: item_id}) do
    case Ids.parse_work_item_id(item_id) do
      {:ok, item_id} ->
        from work_order in Views.WorkOrder, where: work_order.root_work_item_id == ^item_id

      :error ->
        none()
    end
  end

  defp listable_work_orders(_scope), do: none()

  defp none, do: from(work_order in Views.WorkOrder, where: false)

  defp with_root(query) do
    from work_order in query,
      left_join: root in assoc(work_order, :root_work_item),
      preload: [
        root_work_item:
          {root, [:request_text, :acceptance_text, :commitment_text, :result_text, :runner]}
      ]
  end

  defp where_floor(query, nil), do: query
  defp where_floor(query, floor_id), do: where(query, [o], o.floor_id == ^floor_id)

  def submit_work_order(scope, attrs, opts \\ []) do
    with :ok <- Policy.authorize(scope, :submit_work_order),
         {:ok, params} <- Params.submit_work_order(attrs),
         {:ok, params} <- resolve_customer(scope, params),
         {:ok, params} <- freeze_revision(scope, params, attachment_entries(attrs)) do
      id = Ids.new_work_order_id()

      {params, texts} =
        params
        |> Map.merge(%{
          root_work_item_id: Ids.new_work_item_id(),
          submitted_by_user_id: scope.subject_id
        })
        |> Text.refer(id, [:request, :acceptance])

      execute(id, &WorkOrder.submit_work_order(&1, params), texts, opts)
    end
  end

  def commit_work_item(scope, work_item_id, attrs, opts \\ []) do
    with {:ok, params} <- Params.commit_work_item(attrs),
         {:ok, params} <- authorize_work_item(scope, :commit, work_item_id, params) do
      {params, texts} = Text.refer(params, params.work_order_id, [:understanding])
      execute(params.work_order_id, &WorkOrder.commit_work_item(&1, params), texts, opts)
    end
  end

  def push_back_work_item(scope, work_item_id, attrs, opts \\ []) do
    with {:ok, params} <- Params.push_back_work_item(attrs),
         {:ok, params} <- authorize_work_item(scope, :push_back, work_item_id, params) do
      {params, texts} = Text.refer(params, params.work_order_id, [:reasons])
      execute(params.work_order_id, &WorkOrder.push_back_work_item(&1, params), texts, opts)
    end
  end

  def amend_work_item(scope, work_item_id, attrs, opts \\ []) do
    with {:ok, params} <- Params.amend_work_item(attrs),
         {:ok, params} <- authorize_work_item(scope, :amend, work_item_id, params) do
      {params, texts} =
        params
        |> Map.put(:amended_by_user_id, Policy.user_id(scope))
        |> Text.refer(params.work_order_id, [:reply, :request, :acceptance])

      with {:ok, state} <-
             execute(params.work_order_id, &WorkOrder.amend_work_item(&1, params), texts, opts),
           {:ok, _runner} <- release_image_hold(params) do
        {:ok, state}
      end
    end
  end

  defp release_image_hold(params) do
    release = %{
      work_order_id: params.work_order_id,
      retried_by_user_id: params.amended_by_user_id,
      reason_text_id: nil,
      at: DateTime.utc_now()
    }

    RunnerStream.execute(params.work_item_id, &Runner.amend(&1, release))
  end

  def return_work_item(scope, work_item_id, attrs, opts \\ []) do
    with {:ok, params} <- Params.return_work_item(attrs),
         {:ok, params} <- authorize_work_item(scope, :return, work_item_id, params),
         {:ok, attachments} <- Attachments.references(attachment_entries(attrs)) do
      with_bundles(params, fn bundles ->
        {params, texts} =
          params
          |> Map.merge(%{attachments: attachments, bundles: bundles})
          |> Text.refer(params.work_order_id, [:result])

        execute(params.work_order_id, &WorkOrder.return_work_item(&1, params), texts, opts)
      end)
    end
  end

  def empty_deliverables(%Views.WorkItem{parent_id: nil, returned_attempt: attempt} = item)
      when is_integer(attempt) do
    bundled =
      for %{kind: "returned", attempt: ^attempt, label: label} <- item.attachments, do: label

    item.work_order_id
    |> to_string()
    |> Repositories.deliverable_names()
    |> Enum.reject(&((&1 <> ".bundle") in bundled))
  end

  def empty_deliverables(_item), do: []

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

  def accept_work_item(scope, work_item_id, attrs, opts \\ []) do
    with {:ok, params} <- Params.accept_work_item(attrs),
         {:ok, params} <- authorize_work_item(scope, :accept, work_item_id, params) do
      params = Map.put(params, :accepted_by_user_id, Policy.user_id(scope))
      execute(params.work_order_id, &WorkOrder.accept_work_item(&1, params), %{}, opts)
    end
  end

  def reject_work_item(scope, work_item_id, attrs, opts \\ []) do
    with {:ok, params} <- Params.reject_work_item(attrs),
         {:ok, params} <- authorize_work_item(scope, :reject, work_item_id, params) do
      {params, texts} =
        params
        |> Map.put(:rejected_by_user_id, Policy.user_id(scope))
        |> Text.refer(params.work_order_id, [:reason])

      execute(params.work_order_id, &WorkOrder.reject_work_item(&1, params), texts, opts)
    end
  end

  def create_child(scope, parent_id, attrs) do
    with {:ok, work_order} <- create_child_work_item(scope, parent_id, attrs),
         {:ok, parent_id} <- Ids.parse_work_item_id(parent_id) do
      child_id = List.last(work_order.work_items[parent_id].child_ids)
      {:ok, Views.WorkItem |> Repo.get!(child_id) |> Repo.preload(WorkItems.preloads())}
    end
  end

  def create_child_work_item(scope, parent_id, attrs, opts \\ []) do
    with {:ok, params} <- Params.create_child_work_item(attrs),
         {:ok, parent, revision} <- find_work_item(scope, parent_id),
         :ok <- Policy.authorize(scope, :create_child, parent),
         {:ok, attachments} <- Attachments.references(attachment_entries(attrs)),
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

      execute(parent.work_order_id, &WorkOrder.create_child_work_item(&1, params), texts, opts)
    end
  end

  def change_profile(scope, work_item_id, attrs, opts \\ []) do
    with {:ok, %{profile: name}} <- Params.change_profile(attrs),
         {:ok, item, revision} <- find_work_item(scope, work_item_id),
         :ok <- Policy.authorize(scope, :change_profile, item),
         {:ok, profile} <- Revisions.select_profile(revision.id, item.station_id, name) do
      params = %{
        work_item_id: item.id,
        profile: profile,
        changed_by_user_id: Policy.user_id(scope)
      }

      execute(item.work_order_id, &WorkOrder.change_profile(&1, params), %{}, opts)
    end
  end

  @actions %{
    "commit" => :commit_work_item,
    "push_back" => :push_back_work_item,
    "amend" => :amend_work_item,
    "return" => :return_work_item,
    "accept" => :accept_work_item,
    "reject" => :reject_work_item,
    "cancel" => :cancel_work_item,
    "change_budget" => :change_budget,
    "change_profile" => :change_profile,
    "retry" => :retry_runner
  }

  def act(scope, work_item_id, action, attrs) when is_map_key(@actions, action) do
    with {:ok, _state} <- apply(__MODULE__, @actions[action], [scope, work_item_id, attrs]),
         {:ok, id} <- Ids.parse_work_item_id(work_item_id),
         do: {:ok, Views.WorkItem |> Repo.get!(id) |> Repo.preload(WorkItems.preloads())}
  end

  def act(_scope, _work_item_id, _action, _attrs), do: {:error, :conflict}

  defdelegate attached_files(scope), to: Attachments
  defdelegate validate_attachment_input(entries), to: Matara.Work.Attachments, as: :validate_input
  defdelegate file_attachable?(scope, floor_id, sha256), to: Attachments

  def get_input_file(scope, work_item_id, sha256) when is_binary(sha256) do
    sha256 = String.downcase(sha256)

    with {:ok, item} <- find_runner_item(work_item_id),
         :ok <- Policy.authorize(scope, :read_input, item),
         true <- Attachments.input_attached?(item.id, sha256) || {:error, :not_found} do
      Floors.get_file(scope, floor_id(item.work_order_id), sha256, attached_files(scope))
    end
  end

  def get_input_file(_scope, _work_item_id, _sha256), do: {:error, :not_found}

  defp floor_id(work_order_id),
    do: Repo.one!(from o in Views.WorkOrder, where: o.id == ^work_order_id, select: o.floor_id)

  defp attachment_entries(attrs), do: Map.get(attrs, "attachments", [])

  def cancel_work_item(scope, work_item_id, attrs, opts \\ []) do
    with {:ok, params} <- Params.cancel_work_item(attrs),
         {:ok, params} <- authorize_work_item(scope, :cancel, work_item_id, params) do
      {params, texts} =
        params
        |> Map.put(:cancelled_by_user_id, Policy.user_id(scope))
        |> Text.refer(params.work_order_id, [:reason])

      execute(params.work_order_id, &WorkOrder.cancel_work_item(&1, params), texts, opts)
    end
  end

  def report_spend(scope, work_item_id, attrs, opts \\ []) do
    with {:ok, params} <- Params.report_spend(attrs),
         {:ok, params} <- authorize_work_item(scope, :report_spend, work_item_id, params),
         do: execute(params.work_order_id, &WorkOrder.report_spend(&1, params), %{}, opts)
  end

  def change_budget(scope, work_item_id, attrs, opts \\ []) do
    with {:ok, params} <- Params.change_budget(attrs),
         {:ok, params} <- authorize_work_item(scope, :change_budget, work_item_id, params),
         :ok <- Policy.authorize_budget_change(scope, params.delta_nano) do
      params = Map.put(params, :changed_by_user_id, Policy.user_id(scope))
      execute(params.work_order_id, &WorkOrder.change_budget(&1, params), %{}, opts)
    end
  end

  def ask(scope, work_item_id, attrs, opts \\ []),
    do: ask(scope, work_item_id, attrs, Ids.new_ask_id(), opts)

  def post_ask(scope, work_item_id, attrs) do
    id = Ids.new_ask_id()
    with {:ok, _work_order} <- ask(scope, work_item_id, attrs, id, []), do: {:ok, read_ask(id)}
  end

  defp ask(scope, work_item_id, attrs, ask_id, opts) do
    with {:ok, params} <- Params.ask(attrs),
         {:ok, item, _revision} <- find_work_item(scope, work_item_id),
         {:ok, ask_to} <- Policy.ask_to(scope, item) do
      {params, texts} =
        params
        |> Map.merge(%{
          work_item_id: item.id,
          work_order_id: item.work_order_id,
          ask_id: ask_id,
          ask_to: ask_to
        })
        |> Text.refer(item.work_order_id, [:text])

      execute(item.work_order_id, &WorkOrder.ask(&1, params), texts, opts)
    end
  end

  def post_answer(scope, ask_id, attrs) do
    with {:ok, _work_order} <- answer_ask(scope, ask_id, attrs),
         {:ok, id} <- Ids.parse_ask_id(ask_id),
         do: {:ok, read_ask(id)}
  end

  defp read_ask(id), do: Views.Ask |> Repo.get!(id) |> Repo.preload([:text, :answer_text])

  def answer_ask(scope, ask_id, attrs, opts \\ []) do
    with {:ok, params} <- Params.answer_ask(attrs),
         {:ok, ask} <- find_ask(ask_id),
         :ok <- Policy.authorize(scope, :answer, ask) do
      {params, texts} =
        params
        |> Map.merge(%{ask_id: ask.id, answered_by_user_id: Policy.user_id(scope)})
        |> Text.refer(ask.work_order_id, [:answer])

      execute(ask.work_order_id, &WorkOrder.answer_ask(&1, params), texts, opts)
    end
  end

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
         {:ok, item} <- WorkItems.fetch(scope, work_item_id) do
      text = InboxWording.batch(entries)

      case {item.state, List.last(entries)} do
        {"paused", _last} ->
          {:ok,
           %{
             entries: entries,
             pending: pending + length(entries),
             text:
               text <>
                 "\nThe inbox cursor stays in place while your Work Item is paused for budget."
           }}

        {_state, nil} ->
          {:ok, %{entries: [], pending: pending, text: text}}

        {_state, last} ->
          with {:ok, _read_up_to} <- mark_entries_read(scope, work_item_id, last.position),
               do: {:ok, %{entries: entries, pending: pending, text: text}}
      end
    end
  end

  def subscribe_inbox(scope, work_item_id) do
    with {:ok, id} <- authorize_inbox(scope, work_item_id),
         do: Phoenix.PubSub.subscribe(Matara.PubSub, InboxProjection.topic(id))
  end

  def unsubscribe_inbox(work_item_id),
    do: Phoenix.PubSub.unsubscribe(Matara.PubSub, InboxProjection.topic(work_item_id))

  def get_runner_view(scope, work_item_id) do
    with {:ok, item} <- authorize_own_work_item(scope, :read_runner_view, work_item_id),
         do: RunnerView.get(scope, item)
  end

  def get_runner_bootstrap(scope, work_item_id) do
    with {:ok, item} <- authorize_own_work_item(scope, :read_runner_view, work_item_id),
         do: RunnerView.bootstrap(scope, item)
  end

  defdelegate extension_for_runner(scope, work_item_id, identifier),
    to: RunnerView,
    as: :extension

  defdelegate authorize_repository_creation(scope, work_item_id),
    to: RepositoryAccess,
    as: :authorize_creation

  defdelegate authorize_repository_access(scope, action, work_order_id),
    to: RepositoryAccess,
    as: :authorize

  defdelegate record_repository_created(work_order, repository),
    to: RepositoryAccess,
    as: :record_created

  defdelegate notify_repository_created(work_order), to: RepositoryAccess, as: :notify

  defdelegate history_kinds, to: History, as: :kinds
  defdelegate parse_work_item_id(id), to: Ids
  defdelegate parse_ask_id(id), to: Ids
  defdelegate work_item_wanted(row), to: Views.WorkItemWanted, as: :wanted
  defdelegate setup_output(runner), to: Views.WorkItemRunner

  defdelegate refresh_runner_scope(scope), to: RunnerTokens, as: :refresh
  defdelegate runner_command_allowed(scope), to: RunnerView, as: :command_allowed
  defdelegate work_item_ended?(item), to: RunnerView, as: :ended?

  def subscribe_work_item_ended(work_item_id),
    do: Phoenix.PubSub.subscribe(Matara.PubSub, InboxProjection.ended_topic(work_item_id))

  def unsubscribe_work_item_ended(work_item_id),
    do: Phoenix.PubSub.unsubscribe(Matara.PubSub, InboxProjection.ended_topic(work_item_id))

  def get_runner_wake(scope, work_item_id) do
    with {:ok, item} <- authorize_own_work_item(scope, :read_inbox, work_item_id),
         do: {:ok, RunnerView.wake(item)}
  end

  defp authorize_own_work_item(scope, action, work_item_id) do
    with {:ok, item} <- WorkItems.fetch(scope, work_item_id),
         :ok <- Policy.authorize(scope, action, item),
         do: {:ok, item}
  end

  def report_heartbeat(scope, work_item_id, attrs) do
    with {:ok, item} <- authorize_runner(scope, :report_heartbeat, work_item_id),
         {:ok, run} <- RunnerReport.heartbeat(attrs),
         do: Runners.report_heartbeat(item, run)
  end

  def report_heartbeats(scope, floor_id, attrs) do
    with :ok <- Policy.authorize(scope, :report_heartbeats),
         {:ok, floor_id} <- existing_floor(floor_id),
         {:ok, beats} <- RunnerReport.heartbeats(attrs) do
      Runners.report_heartbeats(floor_id, beats)
      {:ok, %{}}
    end
  end

  def list_runs(scope, floor_id, page) do
    with :ok <- Policy.authorize(scope, :list_runs),
         {:ok, floor_id} <- existing_floor(floor_id),
         {:ok, page} <-
           floor_id
           |> runs()
           |> Page.paginate(:id, page, & &1, Ids.work_item_id_format())
           |> Page.map_page(&run/1) do
      {:ok, %{page | next_after: page.next_after && to_string(page.next_after)}}
    end
  end

  defp runs(floor_id) do
    from wanted in Views.WorkItemWanted,
      join: item in Views.WorkItem,
      on: item.id == wanted.id,
      join: work_order in Views.WorkOrder,
      on: work_order.id == wanted.work_order_id,
      join: revision in ^Revisions.revisions(),
      on: revision.id == work_order.revision_id,
      join: station in ^Revisions.stations(),
      on: station.id == item.station_id,
      left_join: runner in Views.WorkItemRunner,
      on: runner.id == wanted.id,
      where: work_order.floor_id == ^floor_id,
      where:
        fragment(
          "(?, ?->>'value') IS DISTINCT FROM ('stopped', 'stopped')",
          wanted.value,
          runner.actual
        ),
      select: %{
        id: wanted.id,
        wanted: wanted,
        actual: runner.actual,
        supplying_station_id: station.id,
        station_name: station.name,
        profiles: station.profiles,
        profile_name: item.profile,
        image:
          fragment(
            "CASE WHEN json_typeof(? #> '{docker,image}') = 'string' THEN ? #>> '{docker,image}' END",
            revision.runtime,
            revision.runtime
          )
      }
  end

  defp run(row) do
    with {:ok, profile} <- Revisions.selected_profile(row.profiles, row.profile_name) do
      {:ok,
       %{
         work_item_id: to_string(row.id),
         supplying_station_id: row.supplying_station_id,
         station_name: row.station_name,
         profile: profile,
         wanted: Views.WorkItemWanted.wanted(row.wanted),
         actual: row.actual,
         image: row.image
       }}
    end
  end

  def park_runner(scope, work_item_id) do
    with {:ok, item} <- authorize_runner(scope, :park, work_item_id),
         do: Runners.park(item)
  end

  def clear_parked(scope, work_item_id) do
    with {:ok, item} <- authorize_runner(scope, :clear_parked, work_item_id),
         do: Runners.clear_parked(item)
  end

  def report_actual(scope, work_item_id, attrs) do
    with :ok <- Policy.authorize(scope, :report_actual),
         {:ok, item} <- find_runner_item(work_item_id),
         {:ok, facts} <- RunnerReport.actual(attrs),
         :ok <- Runners.fence_actual(item, facts),
         {:ok, row} <- Runners.report_actual(item, facts),
         {:ok, _runner} <-
           RunnerStream.execute(item.id, &Runner.report_actual(&1, actual_params(item, row))),
         do: {:ok, Runners.get(item)}
  end

  def report_session(scope, work_item_id, attrs) do
    with {:ok, item} <- authorize_runner(scope, :report_session, work_item_id),
         {:ok, facts, output} <- RunnerReport.session(attrs),
         {:ok, row} <- Runners.report_session(item, facts, output),
         {:ok, _runner} <-
           RunnerStream.execute(item.id, &Runner.report_session(&1, session_params(item, row))),
         do: {:ok, Runners.get(item)}
  end

  def retry_runner(scope, work_item_id, attrs) do
    with {:ok, params} <- Params.retry_runner(attrs),
         {:ok, item} <- authorize_runner(scope, :retry_runner, work_item_id) do
      {params, texts} =
        params
        |> Map.merge(%{
          work_order_id: item.work_order_id,
          retried_by_user_id: Policy.user_id(scope),
          work_item_state: item.state,
          at: DateTime.utc_now()
        })
        |> Text.refer(item.work_order_id, [:reason])

      RunnerStream.execute(item.id, &Runner.retry(&1, params), [&Text.insert(&1, &2, texts)])
    end
  end

  defp actual_params(item, %{actual: actual}) do
    %{
      value: actual["value"],
      crashes: actual["crashes"],
      reason: actual["reason"],
      run: actual["run"],
      work_item_state: item.state
    }
  end

  defp session_params(item, %{session: session}) do
    {:ok, since, _offset} = DateTime.from_iso8601(session["since"])

    %{
      status: session["status"],
      reason: session["reason"],
      since: since,
      run: session["run"],
      work_item_state: item.state
    }
  end

  def mint_runner_token(scope, work_item_id, attrs) do
    with :ok <- Policy.authorize(scope, :mint_runner_token),
         {:ok, item} <- find_runner_item(work_item_id),
         {:ok, %{run: run}} <- Input.parse_input(attrs, run: :positive),
         do: RunnerTokens.mint(item, run)
  end

  defdelegate authenticate_runner_token(token), to: RunnerTokens, as: :authenticate

  def revoke_runner_token(scope, token) do
    case Policy.authorize(scope, :revoke_runner_token) do
      :ok -> RunnerTokens.revoke(token)
      {:error, :forbidden} -> {:error, :not_found}
    end
  end

  def append_transcript(scope, work_item_id, attrs) do
    with {:ok, item} <- authorize_runner(scope, :append_transcript, work_item_id),
         do: Transcripts.append(item, scope.station_id, attrs)
  end

  def read_transcript(scope, work_item_id, requested_attempt) do
    with {:ok, item} <- find_runner_item(work_item_id),
         :ok <- Policy.authorize(scope, :read_transcript),
         do: Transcripts.read(item.id, requested_attempt)
  end

  def get_approval_claim(scope, work_item_id) do
    with {:ok, item} <- authorize_runner(scope, :read_approval_claim, work_item_id),
         do: Approvals.get_claim(item)
  end

  def claim_approvals(scope, work_item_id, attrs) do
    with {:ok, item} <- authorize_runner(scope, :claim_approvals, work_item_id),
         do: Approvals.claim(scope, item, attrs)
  end

  def release_approvals(scope, work_item_id, attrs) do
    with {:ok, item} <- authorize_runner(scope, :release_approvals, work_item_id),
         do: Approvals.release(scope, item, attrs)
  end

  def raise_approval_request(scope, work_item_id, attrs) do
    with {:ok, item} <- authorize_runner(scope, :raise_approval_request, work_item_id),
         do: Approvals.raise_request(scope, item, attrs)
  end

  def get_runner_approval_request(scope, work_item_id, id, params) do
    with {:ok, item} <- authorize_runner(scope, :read_approval_request, work_item_id),
         do: Approvals.get_request(scope, item, id, params)
  end

  def close_approval_request(scope, work_item_id, id, attrs) do
    with {:ok, item} <- authorize_runner(scope, :close_approval_request, work_item_id),
         do: Approvals.close_request(scope, item, id, attrs)
  end

  def record_untranslatable_permission(scope, work_item_id, attrs) do
    with {:ok, item} <-
           authorize_runner(scope, :record_untranslatable_permission, work_item_id),
         do: Approvals.record_untranslatable(scope, item, attrs)
  end

  def approval_revision(scope, work_item_id) do
    with {:ok, item} <- authorize_runner(scope, :read_approval_revision, work_item_id),
         do: Approvals.revision(item)
  end

  def list_approval_requests(%Scope{kind: :person} = scope, page),
    do: Approvals.list_waiting(answerable_requests(scope), page)

  def list_approval_requests(_scope, _page), do: {:error, :forbidden}

  def get_approval_request(%Scope{kind: :person} = scope, id),
    do: Approvals.get(answerable_requests(scope), id)

  def get_approval_request(_scope, _id), do: {:error, :forbidden}

  def answer_approval_request(%Scope{kind: :person} = scope, id, attrs),
    do: Approvals.answer(answerable_requests(scope), Policy.user_id(scope), id, attrs)

  def answer_approval_request(_scope, _id, _attrs), do: {:error, :forbidden}

  def waiting_approval_order_count(scope),
    do: Approvals.waiting_order_count(answerable_requests(scope))

  defp answerable_requests(scope), do: Approvals.answerable(scope)

  def subscribe_heartbeats(scope, work_order_id) do
    with {:ok, id} <- visible_work_order_id(scope, work_order_id),
         do: Phoenix.PubSub.subscribe(Matara.PubSub, Runners.topic(id))
  end

  def unsubscribe_heartbeats(work_order_id),
    do: Phoenix.PubSub.unsubscribe(Matara.PubSub, Runners.topic(work_order_id))

  defp authorize_runner(scope, action, work_item_id) do
    with {:ok, item} <- find_runner_item(work_item_id),
         :ok <- Policy.authorize(scope, action, item),
         do: {:ok, item}
  end

  defp find_runner_item(work_item_id) do
    with {:ok, id} <- Ids.parse_work_item_id(work_item_id),
         %{} = item <-
           Repo.one(
             from item in Views.WorkItem,
               where: item.id == ^id,
               select:
                 map(item, [
                   :id,
                   :work_order_id,
                   :parent_id,
                   :station_id,
                   :customer_station_id,
                   :state,
                   :attempt
                 ])
           ) do
      {:ok, item}
    else
      _ -> {:error, :not_found}
    end
  end

  defp existing_floor(floor_id) do
    with {:ok, id} <- Input.parse_uuid(floor_id),
         true <- Floors.floor_exists?(id) do
      {:ok, id}
    else
      _ -> {:error, :not_found}
    end
  end

  defp authorize_inbox(scope, work_item_id) do
    with {:ok, found, _revision} <- find_work_item(scope, work_item_id),
         :ok <- Policy.authorize(scope, :read_inbox, found),
         do: {:ok, found.id}
  end

  defp parse_position(position) when is_integer(position) and position >= 0, do: {:ok, position}
  defp parse_position(_position), do: Input.invalid_input(:position, "must be a position")

  defp find_ask(ask_id) do
    with {:ok, id} <- Ids.parse_ask_id(ask_id),
         %Views.Ask{} = ask <- Repo.get(Views.Ask, id) do
      {:ok, ask}
    else
      _ -> {:error, :not_found}
    end
  end

  defp target(%{supplier: name}) when is_binary(name), do: {:name, name}
  defp target(%{supplying_station_id: id}), do: {:id, id}

  defp authorize_work_item(scope, action, work_item_id, params) do
    with {:ok, found, revision} <- find_work_item(scope, work_item_id),
         :ok <- Policy.authorize(scope, action, found) do
      {:ok,
       Map.merge(params, %{
         work_item_id: found.id,
         work_order_id: found.work_order_id,
         handoff_rounds: revision.handoff_rounds
       })}
    end
  end

  defp find_work_item(scope, work_item_id) do
    with {:ok, id} <- Ids.parse_work_item_id(work_item_id),
         %{} = found <-
           Repo.one(
             from item in Views.WorkItem,
               join: work_order in Views.WorkOrder,
               on: work_order.id == item.work_order_id,
               where: item.id == ^id,
               select: %{
                 id: item.id,
                 work_order_id: item.work_order_id,
                 parent_id: item.parent_id,
                 station_id: item.station_id,
                 customer_station_id: item.customer_station_id,
                 revision_id: work_order.revision_id
               }
           ),
         {:ok, revision} <- Revisions.get_revision(scope, found.revision_id) do
      {:ok, found, revision}
    else
      {:error, reason} -> {:error, reason}
      _ -> {:error, :not_found}
    end
  end

  defp resolve_customer(scope, %{customer_email: email} = params) when is_binary(email) do
    case Accounts.get_person_by_email(scope, email) do
      {:ok, person} ->
        {:ok, %{Map.delete(params, :customer_email) | customer_id: person.id}}

      {:error, :not_found} ->
        Input.invalid_input(:customer_email, "must identify a visible person")
    end
  end

  defp resolve_customer(_scope, %{customer_id: id} = params) when is_binary(id) do
    if Accounts.person_exists?(id),
      do: {:ok, Map.delete(params, :customer_email)},
      else: Input.invalid_input(:customer_id, "must identify a person")
  end

  defp resolve_customer(_scope, params), do: {:ok, Map.delete(params, :customer_email)}

  defp freeze_revision(scope, params, entries) do
    Repo.transact(fn ->
      with {:ok, %{floor_id: floor_id, revision_id: revision_id, station_id: station_id}} <-
             Revisions.freeze_for_order(scope, params.floor_id, params.revision_id),
           :ok <- Revisions.check_extension_references(revision_id),
           :ok <- Revisions.check_secret_references(floor_id, revision_id),
           {:ok, profile} <- Revisions.select_profile(revision_id, station_id, params.profile),
           {:ok, attachments} <- Attachments.floor_references(scope, floor_id, entries) do
        {:ok,
         params
         |> Map.merge(%{
           floor_id: floor_id,
           revision_id: revision_id,
           profile: profile,
           attachments: attachments
         })
         |> Map.put(:station_id, station_id)}
      end
    end)
  end

  defp execute(id, action, texts, opts) do
    opts =
      Keyword.merge(opts,
        partition_id: Partition.id(),
        stream_type: "work_order",
        attempts: 3,
        projections: [
          &Text.insert(&1, &2, texts),
          &Views.WorkOrder.project/2,
          &Views.WorkItem.project/2,
          &Views.WorkItemAttachment.project/2,
          &Views.Ask.project/2
        ]
      )

    EventStore.execute(to_string(id), work_order(id), action, opts)
  end

  defp work_order(id) do
    %Aggregate{
      initial: %WorkOrder{id: id},
      apply: &WorkOrder.apply_event/2,
      encode: &Codec.encode/1,
      decode: &Codec.decode/1
    }
  end
end
