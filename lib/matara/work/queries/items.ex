defmodule Matara.Work.Queries.Items do
  import Ecto.Query
  import Matara.Work.Access, only: [items: 1]

  alias Matara.{Page, Repo}
  alias Matara.Work.Item

  def troubled_items(scope, order_id, page) do
    query =
      from item in items(scope),
        where: item.order_id == ^order_id and item.state not in ^Item.final_states(),
        where:
          not is_nil(item.held_kind) or
            fragment("?->>'value'", item.actual) in ["crashed", "waiting"] or
            fragment("jsonb_typeof(?) = 'object'", item.not_responding),
        select: %{
          id: item.id,
          station_id: item.station_id,
          title: item.title,
          state: item.state,
          held_kind: item.held_kind,
          held_detail: item.held_detail,
          wanted_reason: fragment("?->>'reason'", item.wanted),
          wanted_detail: fragment("?->>'detail'", item.wanted),
          wanted_since: fragment("?->>'since'", item.wanted),
          actual:
            fragment(
              """
              jsonb_build_object(
                'value', ?->'value',
                'crashes', ?->'crashes',
                'waiting_for', ?->'waiting_for',
                'reason', ?->'reason',
                'since', ?->'since',
                'run', ?->'run'
              )
              """,
              item.actual,
              item.actual,
              item.actual,
              item.actual,
              item.actual,
              item.actual
            ),
          silence:
            fragment(
              """
              CASE WHEN jsonb_typeof(?) = 'object' THEN
                jsonb_build_object('heard_at', ?->'heard_at', 'since', ?->'since', 'run', ?->'run')
              END
              """,
              item.not_responding,
              item.not_responding,
              item.not_responding,
              item.not_responding
            )
        }

    Page.paginate(query, :id, page, &Function.identity/1)
  end

  def item_state_counts(scope, order_id) do
    from(i in items(scope),
      where: i.order_id == ^order_id,
      group_by: [i.station_id, i.state, not is_nil(i.held_kind)],
      select:
        {%{station_id: i.station_id, state: i.state, held_kind: not is_nil(i.held_kind)}, count()}
    )
    |> Repo.all()
  end

  def item_titles(scope, order_id, ids) do
    Repo.all(
      from i in items(scope),
        where: i.order_id == ^order_id and i.id in ^ids,
        select: {i.id, i.title}
    )
    |> Map.new()
  end
end
