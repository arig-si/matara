defmodule MataraWeb.Mcp.CustomerTrouble do
  @moduledoc false

  import Ecto.Query

  alias Matara.History.Event
  alias Matara.Repo
  alias Matara.Work.Page

  @fields ~w(id station_id title state held_kind held_detail wanted actual not_responding)a
  @kinds ~w(hold crashed waiting silence)a
  @iso_timestamp "^[0-9]{4}-[0-9]{2}-[0-9]{2}[Tt ][0-9]{2}:[0-9]{2}:[0-9]{2}" <>
                   "([.][0-9]+)?([Zz]|[+-][0-9]{2}(:?[0-9]{2})?)$"
  @related_record_events ~w(question_asked question_answered question_closed repository_created
                            work_order_changed approval_request_raised approval_request_answered
                            approval_request_closed approval_untranslatable)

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

    # Keep the current trouble predicate aligned with the partial index.
    query =
      from(item in items,
        as: :troubled_item,
        where: fragment("? NOT IN ('accepted', 'cancelled')", item.state),
        where:
          fragment(
            """
            ? IS NOT NULL OR ?->>'value' IN ('crashed', 'waiting')
            OR jsonb_typeof(?) = 'object'
            """,
            item.held_kind,
            item.actual,
            item.not_responding
          ),
        select: map(item, ^@fields),
        select_merge: ^predicates
      )

    if cutoff do
      any_finding =
        Enum.reduce(Map.values(predicates), dynamic(false), fn predicate, acc ->
          dynamic(^predicate or ^acc)
        end)

      where(query, ^any_finding)
    else
      query
    end
  end

  defp hold(nil), do: dynamic([item], not is_nil(item.held_kind))

  defp hold(cutoff) do
    wanted_hold =
      dynamic([item], fragment("?->>'reason' = 'held_' || ?", item.wanted, item.held_kind))

    since = dynamic([item], fragment("?->>'since'", item.wanted))
    timely_wanted = timely(since, cutoff)

    # A masked Hold can use the latest Item mutation as evidence. Question,
    # approval and repository events describe related records. A resulting
    # change to Wanted has its own wanted_changed event.
    # Use an exact Item ID range with the matching index order. With a plain
    # equality, PostgreSQL can prefer scanning the global sequence backward.
    latest_at =
      from event in Event,
        where:
          event.order_id == parent_as(:troubled_item).order_id and
            event.item_id >= parent_as(:troubled_item).id and
            event.item_id <= parent_as(:troubled_item).id and
            event.kind not in @related_record_events,
        order_by: [desc: event.item_id, desc: event.order_id, desc: event.seq],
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
