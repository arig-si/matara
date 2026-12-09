defmodule Matara.Work.UseCases.WorkOrders do
  @moduledoc """
  Submits a Work Order and reads Work Orders and their History, and appends
  the commands of every slice to the stream of its `Matara.Work.WorkOrder`
  aggregate.

  A member may submit a Work Order. A person reads every Work Order and its
  History; a runner reads the Work Order of its own Work Item, and of its
  History the entries of its own Work Item; a runtime reads none. A caller who
  asks for one Work Order it may not read is refused, and its lists hold only
  what it may read.

  `authorize_work_order/3` finds a Work Order by id and checks that the caller
  may read it, for this slice and for the others that read something of one
  Work Order: its Work Items, Asks, waiting ApprovalRequests and
  Repositories. Only a runner of one of its Work Items pushes to its
  Repositories. Only a person lists the Work Orders screen, counts the Work
  Orders that need them and counts the Work Orders of each Floor.
  """

  import Ecto.Query
  import Matara.Access.Scope, only: [is_member: 1]

  alias Matara.{Accounts, EventStore, Input, Page, Repo, Revisions}
  alias Matara.Access.Scope
  alias Matara.EventStore.Aggregate
  alias Matara.Work.{Codec, History, Ids, Partition, Text, UseCases, Views, WorkOrder}
  alias Matara.Work.Queries
  alias Matara.Work.WorkOrder.Params

  @reads [:get_work_order, :list_work_orders, :list_history, :subscribe_history]
  @root_preloads [:request_text, :acceptance_text, :commitment_text, :result_text, :runner]
  @verbs %{
    get_work_order: "read",
    list_history: "read the History of",
    subscribe_history: "follow the History of",
    list_work_items: "list the Work Items of",
    list_troubled_work_items: "list the troubled Work Items of",
    list_asks: "list the Asks of",
    list_addressed_open_asks: "list the open Asks of",
    list_waiting_approval_requests: "list the waiting ApprovalRequests of",
    list_repositories: "list the Repositories of",
    fetch_repository: "fetch from the Repositories of"
  }

  def get_work_order(scope, id) do
    with :ok <- authorize(scope, :get_work_order),
         {:ok, work_order} <- authorize_work_order(scope, :get_work_order, id) do
      {:ok, Repo.preload(work_order, root_work_item: @root_preloads)}
    end
  end

  def list_work_orders(scope, page) do
    with :ok <- authorize(scope, :list_work_orders),
         {:ok, filters} <-
           Input.parse_input(page, [floor_id: :id, order: ~w(asc desc)], [:floor_id, :order]),
         {:ok, page} <-
           scope
           |> Queries.WorkOrders.listable()
           |> Queries.WorkOrders.with_root()
           |> where_floor(filters[:floor_id])
           |> Page.paginate(:id, page, & &1, Ids.work_order_id_format(), direction(filters)) do
      {:ok, %{page | next_after: page.next_after && to_string(page.next_after)}}
    end
  end

  def list_screen_work_orders(scope, limit) do
    with :ok <- authorize(scope, :list_screen_work_orders) do
      {rows, rest} =
        scope
        |> Queries.WorkOrders.screen_sections()
        |> Enum.reduce_while([], fn section, rows ->
          case limit + 1 - length(rows) do
            0 -> {:halt, rows}
            wanted -> {:cont, rows ++ Repo.all(limit(section, ^wanted))}
          end
        end)
        |> Enum.split(limit)

      {:ok, %{data: rows, more?: rest != []}}
    end
  end

  def floor_work_order_stats(scope, floor_ids) do
    with :ok <- authorize(scope, :floor_work_order_stats) do
      stats =
        scope
        |> Queries.WorkOrders.floor_stats(floor_ids)
        |> Repo.all()
        |> Map.new(&{&1.floor_id, Map.delete(&1, :floor_id)})

      {:ok, stats}
    end
  end

  def needs_you_work_order_count(scope) do
    with :ok <- authorize(scope, :needs_you_work_order_count),
         do: {:ok, Repo.one(Queries.WorkOrders.needs_you(scope))}
  end

  def list_history(scope, work_order_id, page) do
    with :ok <- authorize(scope, :list_history),
         {:ok, %{id: id}} <- authorize_work_order(scope, :list_history, work_order_id),
         {:ok, filters} <- Input.parse_input(page, [order: ~w(asc desc)], [:order]),
         {:ok, query} <-
           Queries.WorkOrders.where_kinds(
             Queries.WorkOrders.readable_history(scope),
             page["kind"]
           ),
         {:ok, page} <-
           query
           |> where([entry], entry.work_order_id == ^id)
           |> Page.paginate_by_seq(page, direction(filters), & &1) do
      {:ok, %{page | data: History.put_texts(page.data)}}
    end
  end

  def subscribe_history(scope, work_order_id) do
    with :ok <- authorize(scope, :subscribe_history),
         {:ok, %{id: id}} <- authorize_work_order(scope, :subscribe_history, work_order_id),
         do: Phoenix.PubSub.subscribe(Matara.PubSub, History.topic(id))
  end

  def authorize_work_order(scope, action, work_order_id) do
    with {:ok, work_order} <- Queries.WorkOrders.fetch(work_order_id),
         :ok <- authorize(scope, action, work_order),
         do: {:ok, work_order}
  end

  def reader?(_work_order, %Scope{kind: :person}), do: true

  def reader?(work_order, %Scope{kind: :runner, subject_id: item_id}),
    do: Queries.WorkItems.in_work_order?(item_id, work_order.id)

  def reader?(_work_order, _scope), do: false

  def submit_work_order(scope, attrs, opts \\ []) do
    with :ok <- authorize(scope, :submit_work_order),
         {:ok, params} <- Params.submit_work_order(attrs),
         {:ok, params} <- resolve_customer(scope, params),
         {:ok, params} <- freeze_revision(scope, params, Map.get(attrs, "attachments", [])) do
      id = Ids.new_work_order_id()

      {params, texts} =
        params
        |> Map.merge(%{
          root_work_item_id: Ids.new_work_item_id(),
          submitted_by_user_id: scope.subject_id
        })
        |> Text.refer(id, [:request, :acceptance])

      append(id, &WorkOrder.submit_work_order(&1, params), texts, opts)
    end
  end

  def append(id, action, texts, opts) do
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
           {:ok, attachments} <- UseCases.Attachments.floor_references(floor_id, entries) do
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

  defp where_floor(query, nil), do: query
  defp where_floor(query, floor_id), do: where(query, [o], o.floor_id == ^floor_id)

  defp direction(%{order: "desc"}), do: :desc
  defp direction(_filters), do: :asc

  defp authorize(scope, :submit_work_order) when is_member(scope), do: :ok

  defp authorize(%Scope{kind: kind}, action) when kind in [:person, :runner] and action in @reads,
    do: :ok

  defp authorize(%Scope{kind: :person}, action)
       when action in [
              :list_screen_work_orders,
              :needs_you_work_order_count,
              :floor_work_order_stats
            ],
       do: :ok

  defp authorize(_scope, _action), do: {:error, :forbidden}

  defp authorize(scope, :push_repository, work_order) do
    if match?(%Scope{kind: :runner}, scope) and reader?(work_order, scope),
      do: :ok,
      else:
        forbidden(
          "Only the runner of a Work Item of Work Order #{work_order.id} can push to its " <>
            "Repositories."
        )
  end

  defp authorize(scope, action, work_order) when is_map_key(@verbs, action) do
    if reader?(work_order, scope),
      do: :ok,
      else:
        forbidden(
          "Only a person or the runner of a Work Item of Work Order #{work_order.id} can " <>
            "#{@verbs[action]} it."
        )
  end

  defp forbidden(message), do: {:error, {:forbidden, message}}
end
