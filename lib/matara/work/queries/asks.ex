defmodule Matara.Work.Queries.Asks do
  import Ecto.Query

  alias Matara.{Page, Repo}
  alias Matara.Work.{Access, Ask}

  @addressed_open %{"state" => "open", "addressed_to" => "me"}
  @ask_fields ~w(id item_id asking_station_id text wait regarding_id state asked_to_kind asked_to_id)a

  def addressed_open_asks(scope, order_id, page) do
    with {:ok, query} <- Ask.filter(scope, order_id, @addressed_open) do
      query
      |> select([ask], map(ask, ^@ask_fields))
      |> select_merge([ask], %{
        asked_at: type(fragment("uuid_extract_timestamp(?)", ask.id), :utc_datetime_usec)
      })
      |> Page.paginate(:id, page, &Function.identity/1)
    end
  end

  def addressed_open_ask_counts(scope, order_id) do
    with {:ok, query} <- Ask.filter(scope, order_id, @addressed_open) do
      counts =
        Repo.all(
          from q in query,
            join: i in ^Access.items(scope),
            on: i.id == q.item_id,
            group_by: i.station_id,
            select: {i.station_id, count()}
        )
        |> Map.new()

      {:ok, counts}
    end
  end
end
