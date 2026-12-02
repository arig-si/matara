defmodule MataraWeb.Mcp.CustomerTrouble do
  @moduledoc false

  import Ecto.Query

  alias Matara.History.Event
  alias Matara.Repo
  alias Matara.Work.{Item, Page}

  @fields ~w(id station_id title state held_kind held_detail wanted actual not_responding)a
  @kinds ~w(hold crashed waiting silence)a
  @iso_timestamp "^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}([.][0-9]+)?(Z|[+-][0-9]{2}:?[0-9]{2})$"

  def page(items, params) do
    items
    |> matching(nil)
    |> Page.list(:id, params, fn item ->
      %{
        work_item_id: item.id,
        station_id: item.station_id,
        title: item.title,
        state: item.state,
        findings: findings(item)
      }
    end)
  end

  def signal(items, cutoff) do
    query = matching(items, cutoff)

    case Repo.one(from item in query, order_by: item.id, limit: 1) do
      nil -> nil
      item -> Map.merge(hd(findings(item)), %{work_item_id: item.id, station_id: item.station_id})
    end
  end

  def timely_hold?(items, cutoff) do
    predicate = hold(cutoff)

    from(item in items, as: :troubled_item, where: ^predicate)
    |> Repo.exists?()
  end

  defp matching(items, cutoff) do
    predicates = %{
      hold: hold(cutoff),
      crashed: actual("crashed", cutoff),
      waiting: actual("waiting", cutoff),
      silence: silence(cutoff)
    }

    any_finding =
      Enum.reduce(Map.values(predicates), dynamic(false), fn predicate, acc ->
        dynamic(^predicate or ^acc)
      end)

    final_states = Item.final_states()

    from(item in items,
      as: :troubled_item,
      where: item.state not in ^final_states,
      where: ^any_finding,
      select: map(item, ^@fields),
      select_merge: ^predicates
    )
  end

  defp hold(nil), do: dynamic([item], not is_nil(item.held_kind))

  defp hold(cutoff) do
    wanted_hold =
      dynamic([item], fragment("?->>'reason' = 'held_' || ?", item.wanted, item.held_kind))

    since = dynamic([item], fragment("?->>'since'", item.wanted))
    timely_wanted = timely(since, cutoff)

    # The latest History row can date a masked Hold. Filtering by date before
    # choosing that row would also admit an item changed after the cutoff.
    latest_at =
      from event in Event,
        where:
          event.order_id == parent_as(:troubled_item).order_id and
            event.item_id == parent_as(:troubled_item).id,
        order_by: [desc: event.seq],
        limit: 1,
        select: event.at

    dynamic(
      [item],
      not is_nil(item.held_kind) and
        ((^wanted_hold and ^timely_wanted) or
           (not coalesce(^wanted_hold, false) and
              subquery(latest_at) <= type(^cutoff, :utc_datetime_usec)))
    )
  end

  defp actual(value, cutoff) do
    matches = dynamic([item], fragment("?->>'value' = ?", item.actual, ^value))
    since = dynamic([item], fragment("?->>'since'", item.actual))
    evidence = timely(since, cutoff)
    dynamic(^matches and ^evidence)
  end

  defp silence(cutoff) do
    since = dynamic([item], fragment("?->>'since'", item.not_responding))
    evidence = timely(since, cutoff)
    dynamic([item], fragment("jsonb_typeof(?) = 'object'", item.not_responding) and ^evidence)
  end

  defp timely(_since, nil), do: dynamic(true)

  defp timely(since, cutoff) do
    # Runtime timestamps are JSON text and may carry a UTC offset. An
    # absent or invalid value supplies no evidence and must not abort the wait.
    dynamic(
      fragment(
        """
        CASE WHEN (?) ~ ?
                   AND pg_input_is_valid(?, 'timestamp with time zone')
          THEN (?)::timestamptz <= (?::timestamp AT TIME ZONE 'UTC')
          ELSE false END
        """,
        ^since,
        ^@iso_timestamp,
        ^since,
        ^since,
        type(^cutoff, :utc_datetime_usec)
      )
    )
  end

  defp findings(item) do
    for kind <- @kinds, item[kind], do: finding(kind, item)
  end

  defp finding(:hold, item) do
    wanted = item.wanted || %{}
    same_hold? = wanted["reason"] == "held_" <> item.held_kind

    %{
      kind: "hold",
      held_kind: item.held_kind,
      held_detail: item.held_detail || if(same_hold?, do: wanted["detail"]),
      since: if(same_hold?, do: wanted["since"])
    }
  end

  defp finding(:crashed, item) do
    runtime_finding("crashed", item.actual, [:crashes, :reason, :since, :run])
  end

  defp finding(:waiting, item) do
    runtime_finding("waiting", item.actual, [:waiting_for, :reason, :since, :run])
  end

  defp finding(:silence, item) do
    runtime_finding("not_responding", item.not_responding, [:since, :run, :heard_at])
  end

  defp runtime_finding(kind, source, fields) do
    Map.new(fields, fn field -> {field, source[Atom.to_string(field)]} end)
    |> Map.put(:kind, kind)
  end
end
