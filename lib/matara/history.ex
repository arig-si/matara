defmodule Matara.History do
  @moduledoc "Scoped replay and notifications for committed Work Order changes."

  import Ecto.Query
  alias Matara.Accounts.User
  alias Matara.Floors.Station
  alias Matara.History.Event
  alias Matara.Repo
  alias Matara.Work.{Access, ApprovalRequest, Input, Item, Page}

  @orders_topic "work-orders"
  @questions_topic "work-questions"
  @question_events ~w(question_asked question_answered question_closed)
  @approval_revision_kinds ~w(approval_request_answered approval_request_closed)
  @approval_kinds ["approval_request_raised" | @approval_revision_kinds]
  @screen_kinds ~w(created committed question_asked question_answered returned accepted
                   rejected pushed_back paused cancelled approval_untranslatable) ++
                  @approval_kinds
  @inbox_hold_reasons ~w(held_gave_up held_crashes held_image_incompatible)
  @hold_reasons ["held_not_responding" | @inbox_hold_reasons]
  @event_fields [:target_station_id, :from_state, :to_state, :attempt]
  @event_options [
    :actor,
    :refresh_wanted,
    :wanted_item_id,
    :explicit_act,
    :previous_wanted,
    :approval_run_ended
  ]
  @inbox_cursors %{item_id: :binary_id, cursor: :integer}

  def subscribe_orders, do: Phoenix.PubSub.subscribe(Matara.PubSub, @orders_topic)

  def subscribe_questions, do: Phoenix.PubSub.subscribe(Matara.PubSub, @questions_topic)

  def subscribe(scope, order_id) do
    with {:ok, scope} <- Access.refresh(scope),
         {:ok, _order} <- Access.order(scope, order_id) do
      Phoenix.PubSub.subscribe(Matara.PubSub, topic(order_id))
    end
  end

  def unsubscribe(order_id), do: Phoenix.PubSub.unsubscribe(Matara.PubSub, topic(order_id))

  def list_events(scope, order_id, page) do
    with {:ok, query} <- visible_events(scope, order_id),
         {:ok, filters} <- Input.parse(page, [order: ~w(asc desc)], [:order]),
         {:ok, query} <- filter_kinds(query, page["kind"]) do
      direction = if filters[:order] == "desc", do: :desc, else: :asc
      query |> with_approval_detail() |> Page.history(page, direction, &Event.project/1)
    end
  end

  def list_screen_events(scope, order_id, page) do
    with {:ok, query} <- visible_events(scope, order_id) do
      query
      |> where(
        [event],
        event.kind in ^@screen_kinds or
          (event.kind == "wanted_changed" and
             fragment("?->>'reason'", event.detail) in ^@hold_reasons)
      )
      |> with_approval_detail()
      |> Page.history(page, :desc, &Event.project/1)
    end
  end

  defp visible_events(scope, order_id) do
    with {:ok, scope} <- Access.refresh(scope),
         {:ok, order} <- Access.order(scope, order_id) do
      readable =
        from item in Access.items(scope), where: item.order_id == ^order.id, select: item.id

      {:ok, from(e in Event, where: e.order_id == ^order.id and e.item_id in subquery(readable))}
    end
  end

  defp with_approval_detail(query) do
    from event in query,
      left_join: request in ApprovalRequest,
      on:
        event.kind in ^@approval_kinds and event.item_id == request.item_id and
          fragment("(?->>'approval_request_id')::uuid", event.detail) == request.id,
      select_merge: %{
        detail:
          fragment(
            """
            ? || jsonb_strip_nulls(jsonb_build_object(
              'tool_name', ?,
              'action', CASE WHEN ? = 'approval_request_answered' THEN ? END
            ))
            """,
            event.detail,
            request.tool_name,
            event.kind,
            request.action
          )
      }
  end

  @doc false
  def approval_revision(item_id) do
    Repo.one(
      from event in Event,
        where: event.item_id == ^item_id and event.kind in ^@approval_revision_kinds,
        order_by: [desc: event.seq],
        limit: 1,
        select: event.seq
    ) || 0
  end

  @doc false
  def approval_diagnostic_tool(item_id, request_id) do
    Repo.one(
      from event in Event,
        where: event.item_id == ^item_id and event.kind == "approval_untranslatable",
        where: fragment("?->>'request_id'", event.detail) == ^request_id,
        select: fragment("?->>'tool_name'", event.detail)
    )
  end

  @doc false
  def inbox_events(order_id, items) do
    child_kinds =
      ~w(returned pushed_back committed cancelled wanted_changed retried amended rejected)

    own_kinds = ~w(rejected budget_changed amended cursor_moved accepted cancelled)
    first_cursor = Enum.min_by(items, & &1.cursor).cursor

    Repo.all(
      from e in Event,
        join: item in Item,
        on: item.id == e.item_id,
        join: inbox in values(inbox_cursors(items), @inbox_cursors),
        on:
          e.seq > inbox.cursor and
            (e.item_id == inbox.item_id or item.parent_id == inbox.item_id),
        where: e.order_id == ^order_id and e.seq > ^first_cursor,
        where:
          (e.kind in ["question_asked", "question_answered"] and
             fragment("(?->>'target_item_id')::uuid", e.detail) == inbox.item_id) or
            (e.item_id == inbox.item_id and (e.kind in ^own_kinds or not is_nil(e.to_state))) or
            (item.parent_id == inbox.item_id and e.kind in ^child_kinds),
        order_by: e.seq,
        select: {inbox.item_id, {e, item.parent_id}}
    )
  end

  @doc false
  def inbox_hold_reason?(reason), do: reason in @inbox_hold_reasons

  @doc false
  def inbox_held_children(order_id, items) do
    Repo.all(
      from inbox in values(inbox_cursors(items), @inbox_cursors),
        as: :inbox,
        join: child in Item,
        as: :child,
        on: child.parent_id == inbox.item_id,
        inner_lateral_join:
          latest in subquery(
            from e in Event,
              where:
                e.order_id == ^order_id and e.item_id == parent_as(:child).id and
                  e.seq <= parent_as(:inbox).cursor,
              where:
                e.kind in ~w(retried amended rejected cancelled) or
                  (e.kind == "wanted_changed" and
                     fragment("?->>'reason'", e.detail) in ^@inbox_hold_reasons),
              order_by: [desc: e.seq],
              limit: 1,
              select: %{kind: e.kind}
          ),
        on: latest.kind == "wanted_changed",
        select: {inbox.item_id, child.id}
    )
  end

  @doc false
  def inbox_terminal(%{state: state, cursor: cursor} = item)
      when state in ~w(accepted cancelled) and cursor > 0 do
    Repo.one(
      from e in Event,
        where:
          e.order_id == ^item.order_id and e.item_id == ^item.id and
            e.kind == ^state and e.seq <= ^cursor,
        select: e.kind
    )
  end

  def inbox_terminal(_item), do: nil

  defp inbox_cursors(items),
    do: Enum.map(items, &%{item_id: &1.id, cursor: &1.cursor})

  defp filter_kinds(query, nil), do: {:ok, where(query, [e], e.kind in ^Event.kinds())}

  defp filter_kinds(query, value) do
    kinds = if is_binary(value), do: String.split(value, ","), else: List.wrap(value)

    if kinds != [] and Enum.all?(kinds, &(&1 in Event.kinds())),
      do: {:ok, where(query, [event], event.kind in ^kinds)},
      else: Input.invalid(:kind, "must contain History kinds")
  end

  @doc false
  def append(_order, _principal, []), do: :ok

  def append(order, principal, events) do
    actor = actor(principal)
    at = DateTime.utc_now()

    rows =
      Enum.map(events, fn {kind, item, attrs} ->
        true = kind in Event.kinds()

        %{
          order_id: order.id,
          item_id: item.id,
          kind: kind,
          at: at,
          actor: if(attrs[:actor] == :system, do: actor(:system), else: actor),
          target_station_id: attrs[:target_station_id],
          from_state: attrs[:from_state],
          to_state: attrs[:to_state],
          attempt: Map.get(attrs, :attempt, item.attempt),
          detail: Map.drop(attrs, @event_fields ++ @event_options)
        }
      end)

    # The counter row stays locked until commit, so rollbacks consume no sequence numbers.
    count = length(rows)

    {1, [last]} =
      from(counter in "history_counter", select: field(counter, :seq))
      |> Repo.update_all(inc: [seq: count])

    rows
    |> Enum.with_index(last - count + 1)
    |> Enum.map(fn {row, seq} -> Map.put(row, :seq, seq) end)
    |> Enum.chunk_every(1_000)
    |> Enum.each(&Repo.insert_all(Event, &1))
  end

  defp actor(:system), do: %{kind: "system", id: nil, name: "Matara"}

  defp actor(%{kind: :person, subject_id: id}),
    do: %{kind: "person", id: id, name: Repo.get!(User, id).email}

  defp actor(%{kind: :runner, station_id: id}),
    do: %{kind: "runner", id: id, name: Repo.get!(Station, id).name}

  defp actor(%{kind: :runtime}), do: %{kind: "runtime", id: nil, name: "Runtime"}

  @doc false
  def notify(order_id, events) do
    Phoenix.PubSub.broadcast(Matara.PubSub, topic(order_id), {:history_changed, order_id})
    Phoenix.PubSub.broadcast(Matara.PubSub, @orders_topic, :orders_changed)

    if Enum.any?(events, fn {kind, _item, _attrs} -> kind in @question_events end) do
      Phoenix.PubSub.broadcast(Matara.PubSub, @questions_topic, :questions_changed)
    end
  end

  defp topic(order_id), do: "work-history:#{order_id}"
end
