defmodule Matara.Work.UseCases.Events do
  import Ecto.Query
  alias Matara.Input
  alias Matara.Page
  alias Matara.Work.{Event, History, Queries}

  @approval_revision_kinds ~w(approval_request_answered approval_request_closed)
  @approval_kinds ["approval_request_raised" | @approval_revision_kinds]
  @screen_kinds ~w(created committed ask_asked ask_answered returned accepted
                   rejected pushed_back paused cancelled approval_untranslatable) ++
                  @approval_kinds
  @hold_reasons ["held_not_responding" | Event.inbox_hold_reasons()]

  def subscribe(scope, order_id) do
    with {:ok, _order} <- Queries.Orders.fetch_visible_order(scope, order_id) do
      Phoenix.PubSub.subscribe(Matara.PubSub, History.topic(order_id))
    end
  end

  def list_events(scope, order_id, page) do
    with {:ok, query} <- visible_events(scope, order_id),
         {:ok, filters} <- Input.parse_input(page, [order: ~w(asc desc)], [:order]),
         {:ok, query} <- filter_kinds(query, page["kind"]) do
      direction = if filters[:order] == "desc", do: :desc, else: :asc
      Page.paginate_by_seq(query, page, direction, &Event.project/1)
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
      |> Page.paginate_by_seq(page, :desc, &Event.project/1)
    end
  end

  defp visible_events(scope, order_id) do
    with {:ok, order} <- Queries.Orders.fetch_visible_order(scope, order_id) do
      readable =
        from item in Queries.Items.visible_items(scope),
          where: item.order_id == ^order.id,
          select: item.id

      {:ok, from(e in Event, where: e.order_id == ^order.id and e.item_id in subquery(readable))}
    end
  end

  defp filter_kinds(query, nil), do: {:ok, where(query, [e], e.kind in ^Event.kinds())}

  defp filter_kinds(query, value) do
    kinds = if is_binary(value), do: String.split(value, ","), else: List.wrap(value)

    if kinds != [] and Enum.all?(kinds, &(&1 in Event.kinds())),
      do: {:ok, where(query, [event], event.kind in ^kinds)},
      else: Input.invalid_input(:kind, "must contain History kinds")
  end
end
