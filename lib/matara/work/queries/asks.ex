defmodule Matara.Work.Queries.Asks do
  import Ecto.Query
  import Matara.Input, only: [parse_input: 3]
  import Matara.Repo, only: [fetch: 2]
  import Matara.Work.Ask, only: [recipient_fields: 1]
  import Matara.Work.Queries.Items, only: [visible_items: 1]

  alias Matara.Access.Scope
  alias Matara.{Input, Page, Repo}
  alias Matara.Work.{Ask, Item}
  alias Matara.Work.Queries.Items

  @states ~w(open answered closed)
  @addressed_open %{"state" => "open", "addressed_to" => "me"}
  @ask_fields ~w(id item_id asking_station_id text wait regarding_id state asked_to_kind asked_to_id)a

  def fetch_visible_ask(%Scope{kind: :runner, subject_id: item_id, station_id: station_id}, id)
      when is_binary(id) do
    query =
      from ask in Ask,
        join: item in Item,
        on: item.id == ask.item_id,
        where:
          ask.asked_to_kind == "station" and ask.asked_to_id == ^station_id and
            ask.asked_to_item_id == ^item_id and
            (item.id == ^item_id or item.parent_id == ^item_id),
        select: {ask, item}

    with {:ok, id} <- Input.parse_uuid(id),
         {_, _} = result <- Repo.one(where(query, [ask], ask.id == ^id)) do
      {:ok, result}
    else
      _ ->
        {:error,
         {:rule,
          "ask_id must identify an Ask addressed to you about Work Item #{item_id} or a Work Item you created."}}
    end
  end

  def fetch_visible_ask(%Scope{kind: :runner}, _id), do: {:error, :not_found}

  def fetch_visible_ask(scope, id) do
    with {:ok, ask} <- fetch(Ask, id),
         {:ok, item} <- Items.fetch_visible_item(scope, ask.item_id) do
      {:ok, {ask, item}}
    end
  end

  def addressed_open_asks(scope, order_id, page) do
    with {:ok, query} <- filter(scope, order_id, @addressed_open) do
      query
      |> select([ask], map(ask, ^@ask_fields))
      |> select_merge([ask], %{
        asked_at: type(fragment("uuid_extract_timestamp(?)", ask.id), :utc_datetime_usec)
      })
      |> Page.paginate(:id, page, &Function.identity/1)
    end
  end

  def addressed_open_ask_counts(scope, order_id) do
    with {:ok, query} <- filter(scope, order_id, @addressed_open) do
      counts =
        Repo.all(
          from q in query,
            join: i in ^visible_items(scope),
            on: i.id == q.item_id,
            group_by: i.station_id,
            select: {i.station_id, count()}
        )
        |> Map.new()

      {:ok, counts}
    end
  end

  def filter(scope, order_id, params) do
    with {:ok, values} <-
           parse_input(params, [state: @states, addressed_to: ["me"]], [:state, :addressed_to]) do
      filters = if values[:addressed_to], do: recipient_fields(scope), else: []
      filters = if state = values[:state], do: [state: state] ++ filters, else: filters
      items = readable_items(scope, values[:addressed_to])
      readable = from i in items, where: i.order_id == ^order_id, select: i.id
      {:ok, where(Ask, [q], q.item_id in subquery(readable)) |> where(^filters)}
    end
  end

  def open_order_count(%{kind: :person} = scope) do
    from(order in subquery(open_orders(scope)), select: count(order.order_id, :distinct))
    |> Repo.one()
  end

  def open_order_count(_scope), do: 0

  def open_orders(%{kind: :person} = scope) do
    from(q in Ask,
      join: item in ^visible_items(scope),
      on: item.id == q.item_id,
      where: q.state == "open",
      where: ^recipient_fields(scope),
      select: %{order_id: item.order_id}
    )
  end

  def addressed_open_asks_by_order(%{kind: :person} = scope) do
    from q in Ask,
      join: item in ^readable_items(scope, "me"),
      on: item.id == q.item_id,
      where: q.state == "open",
      where: ^recipient_fields(scope),
      group_by: item.order_id,
      select: %{
        order_id: item.order_id,
        count: count(),
        oldest_at: type(min(fragment("uuid_extract_timestamp(?)", q.id)), :utc_datetime_usec)
      }
  end

  defp readable_items(%{kind: :runner, subject_id: id}, "me"),
    do: from(i in Item, where: i.id == ^id or i.parent_id == ^id)

  defp readable_items(scope, _recipient), do: visible_items(scope)
end
