defmodule Matara.Work.Queries.Items do
  import Ecto.Query
  import Matara.Repo, only: [fetch: 2]

  alias Matara.Access.Scope
  alias Matara.{Input, Page, Repo}
  alias Matara.Work.Item

  def visible_items(%Scope{kind: :runner, subject_id: item_id}) do
    from item in Item, where: item.id == ^item_id
  end

  def visible_items(%Scope{kind: :person}), do: Item

  def visible_items(%Scope{kind: :runtime}), do: from(item in Item, where: false)

  def fetch_visible_item(scope, id), do: fetch(visible_items(scope), id)

  def fetch_accessible_item(%Scope{kind: :runtime}, id, :runtime), do: fetch(Item, id)

  def fetch_accessible_item(%Scope{kind: :runner, subject_id: item_id} = scope, id, :own_or_child) do
    case Input.parse_uuid(id) do
      {:ok, ^item_id} -> fetch_visible_item(scope, item_id)
      _ -> fetch_accessible_item(scope, id, :child)
    end
  end

  def fetch_accessible_item(%Scope{kind: :runner, subject_id: parent_id}, id, :child)
      when is_binary(id) do
    case fetch(from(item in Item, where: item.parent_id == ^parent_id), id) do
      {:ok, child} ->
        {:ok, child}

      {:error, :not_found} ->
        {:error,
         {:rule, "item_id must identify a Work Item you created from Work Item #{parent_id}."}}
    end
  end

  def fetch_accessible_item(%Scope{kind: :runner}, _id, :child), do: {:error, :not_found}

  def fetch_accessible_item(scope, id, _mode), do: fetch_visible_item(scope, id)

  def list_troubled_items(scope, order_id, page) do
    query =
      from item in visible_items(scope),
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
    from(i in visible_items(scope),
      where: i.order_id == ^order_id,
      group_by: [i.station_id, i.state, not is_nil(i.held_kind)],
      select:
        {%{station_id: i.station_id, state: i.state, held_kind: not is_nil(i.held_kind)}, count()}
    )
    |> Repo.all()
  end

  def item_titles(scope, order_id, ids) do
    Repo.all(
      from i in visible_items(scope),
        where: i.order_id == ^order_id and i.id in ^ids,
        select: {i.id, i.title}
    )
    |> Map.new()
  end
end
