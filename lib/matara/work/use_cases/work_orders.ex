defmodule Matara.Work.UseCases.WorkOrders do
  @moduledoc false

  import Ecto.Query

  alias EventSourcing.Aggregate
  alias Matara.Access.Scope
  alias Matara.Accounts
  alias Matara.EventStore
  alias Matara.Floors
  alias Matara.Ids
  alias Matara.Input
  alias Matara.Page
  alias Matara.Repo
  alias Matara.Revisions
  alias Matara.Work
  alias Matara.Work.Codec
  alias Matara.Work.History
  alias Matara.Work.Partition
  alias Matara.Work.Queries
  alias Matara.Work.Text
  alias Matara.Work.UseCases
  alias Matara.Work.Views
  alias Matara.Work.WorkOrder
  alias Matara.Work.WorkOrder.Params

  @preloads [
    root_work_item: [:request_text, :acceptance_text, :commitment_text, :result_text, :blockers],
    work_items: Queries.WorkItems.preloads(),
    asks: [:text, :answer_text]
  ]
  def get_work_order!(%Scope{} = scope, id, opts \\ []) do
    work_order = Views.WorkOrder |> Queries.WorkOrders.readable_by(scope) |> Repo.get!(id)
    names = Keyword.get(opts, :preload_only, Keyword.keys(@preloads))
    work_order |> Repo.preload(Keyword.take(@preloads, names)) |> Views.WorkOrder.derive()
  end

  def get_work_order_history!(%Scope{} = scope, id) do
    work_order = get_work_order!(scope, id, preload_only: [])

    Views.WorkOrderHistoryEntry
    |> where(work_order_id: ^work_order.id)
    |> order_by(:seq)
    |> Repo.all()
    |> Repo.preload(Views.WorkOrderHistoryEntry.__schema__(:associations))
  end

  def list_work_orders(scope, page) do
    with :ok <- Bodyguard.permit(Work, :list_work_orders, scope),
         {:ok, filters} <-
           Input.parse_input(page, [floor_id: :id, order: ~w(asc desc)], [:floor_id, :order]),
         {:ok, page} <-
           Views.WorkOrder
           |> Queries.WorkOrders.with_root()
           |> where_floor(filters[:floor_id])
           |> Page.paginate(:id, page, & &1, Ids.work_order_id_format(), direction(filters)) do
      {:ok,
       %{
         page
         | data: Enum.map(page.data, &Views.WorkOrder.derive/1),
           next_after: page.next_after && to_string(page.next_after)
       }}
    end
  end

  def list_screen_work_orders(scope, limit, other_waits) do
    with :ok <- Bodyguard.permit(Work, :list_screen_work_orders, scope) do
      {rows, rest} =
        scope
        |> Queries.WorkOrders.screen_sections(other_waits, Floors.floors_including_deleted())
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
    with :ok <- Bodyguard.permit(Work, :floor_work_order_stats, scope) do
      stats =
        floor_ids
        |> Queries.WorkOrders.floor_stats()
        |> Repo.all()
        |> Map.new(&{&1.floor_id, Map.delete(&1, :floor_id)})

      {:ok, stats}
    end
  end

  def list_history(
        scope,
        work_order_id,
        page,
        other \\ %{entries: Queries.WorkOrders.no_other_history_entries(), kinds: []}
      ) do
    with {:ok, %{id: id}} <- authorize_work_order(scope, :list_history, work_order_id),
         {:ok, filters} <- Input.parse_input(page, [order: ~w(asc desc)], [:order]),
         {:ok, query} <-
           other.entries
           |> Queries.WorkOrders.history()
           |> Queries.WorkOrders.where_kinds(page["kind"], History.kinds() ++ other.kinds),
         {:ok, page} <-
           query
           |> where([entry], entry.work_order_id == ^id)
           |> Page.paginate_by_seq(page, direction(filters), &Function.identity/1) do
      {:ok, %{page | data: with_texts(page.data)}}
    end
  end

  def station_names(work_order_id) do
    {:ok, %{revision_id: revision_id}} = Repo.fetch(Views.WorkOrder, work_order_id)
    revision = Revisions.get_revision!(Scope.system(), revision_id)
    Map.new(revision.stations, &{&1.id, &1.name})
  end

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
    |> Repo.preload(:reasons_text)
    |> case do
      [entry] ->
        %{
          reasons: entry.reasons_text && entry.reasons_text.body,
          round: entry.detail["round"],
          rounds: entry.detail["rounds"]
        }

      [] ->
        nil
    end
  end

  def subscribe_work_orders,
    do: Phoenix.PubSub.subscribe(Matara.PubSub, History.work_orders_topic())

  def history_kinds, do: History.kinds()

  def unsubscribe_history(work_order_id),
    do: Phoenix.PubSub.unsubscribe(Matara.PubSub, History.topic(work_order_id))

  def subscribe_history(scope, work_order_id) do
    with {:ok, %{id: id}} <-
           Views.WorkOrder |> Queries.WorkOrders.readable_by(scope) |> Repo.fetch(work_order_id),
         do: Phoenix.PubSub.subscribe(Matara.PubSub, History.topic(id))
  end

  def authorize_work_order(scope, action, work_order_id) do
    with {:ok, work_order} <-
           Views.WorkOrder |> Queries.WorkOrders.readable_by(scope) |> Repo.fetch(work_order_id),
         :ok <- Bodyguard.permit(Work, action, scope, work_order),
         do: {:ok, work_order}
  end

  def submit_work_order(scope, attrs, opts \\ []) do
    with :ok <- Bodyguard.permit(Work, :submit_work_order, scope),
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
    user = Accounts.get_user_by_email(email)

    if user && Bodyguard.permit?(Accounts, :get_user, scope, user),
      do: {:ok, %{Map.delete(params, :customer_email) | customer_id: user.id}},
      else: Input.invalid_input(:customer_email, "must identify a visible user")
  end

  defp resolve_customer(_scope, %{customer_id: id} = params) when is_binary(id) do
    if Accounts.user_exists?(id),
      do: {:ok, Map.delete(params, :customer_email)},
      else: Input.invalid_input(:customer_id, "must identify a user")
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

  defp with_texts(rows) do
    seqs = Enum.map(rows, & &1.seq)

    own =
      from(entry in Views.WorkOrderHistoryEntry, where: entry.seq in ^seqs)
      |> Repo.all()
      |> Map.new(&{&1.seq, &1})

    rows
    |> Enum.map(fn row -> own[row.seq] || struct!(Views.WorkOrderHistoryEntry, row) end)
    |> Repo.preload(Views.WorkOrderHistoryEntry.__schema__(:associations))
  end

  defp where_floor(query, nil), do: query
  defp where_floor(query, floor_id), do: where(query, [o], o.floor_id == ^floor_id)

  defp direction(%{order: "desc"}), do: :desc
  defp direction(_filters), do: :asc
end
