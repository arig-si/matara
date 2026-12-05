defmodule Matara.Work.ApprovalClosing do
  import Ecto.Query
  import Matara.Work.Item, only: [final?: 1]

  alias Matara.Repo
  alias Matara.Work.{ApprovalRequest, ApprovalSession, Item}

  def close_ended_approval_requests(order, value, events) do
    changes =
      Map.new(
        for {_kind, item, attrs} <- events,
            final?(item) or attrs[:run_ended],
            do: {item.id, item}
      )

    if map_size(changes) == 0 do
      {value, []}
    else
      root = Repo.get!(Item, order.root_item_id)

      items =
        if final?(root) do
          order
          |> ApprovalSession.owned_items()
          |> Repo.all()
          |> Enum.reduce(changes, &Map.put(&2, &1.id, &1))
          |> Map.values()
        else
          Map.values(changes)
        end

      retire_ended(items, root, value, events)
    end
  end

  def retire_approval_token(item, token_id) do
    case ApprovalSession.current(item) do
      %{token_id: ^token_id} ->
        ApprovalSession.advance(item)
        approval_closure_events(%{item.id => {item, "session_lost"}})

      _ ->
        []
    end
  end

  def approval_closure_events(reasons) do
    now = DateTime.utc_now()

    reasons
    |> Enum.group_by(fn {_id, {_item, reason}} -> reason end, fn {id, _} -> id end)
    |> Enum.flat_map(fn {reason, ids} ->
      {_, closed} =
        from(request in ApprovalRequest.waiting(),
          where: request.item_id in ^ids,
          select: request
        )
        |> Repo.update_all(set: [state: "closed", closed_at: now, close_reason: reason])

      closed
    end)
    |> Enum.sort_by(& &1.id)
    |> Enum.map(fn request ->
      {item, _reason} = Map.fetch!(reasons, request.item_id)
      {"approval_request_closed", item, approval_event_detail(request)}
    end)
  end

  def approval_event_detail(request) do
    request
    |> Map.take([:attempt, :tool_name, :action, :close_reason])
    |> Map.reject(fn {_key, value} -> is_nil(value) end)
    |> Map.put(:approval_request_id, request.id)
  end

  defp retire_ended(items, root, value, events) do
    run_fences = MapSet.new(for {_, item, %{run_ended: true}} <- events, do: item.id)

    {reasons, value} =
      Enum.reduce(items, {%{}, value}, fn item, {reasons, value} ->
        run_ended? = MapSet.member?(run_fences, item.id)

        reason =
          cond do
            final?(root) -> "order_ended"
            final?(item) -> "item_ended"
            run_ended? -> "run_ended"
          end

        value =
          if run_ended? or ApprovalSession.current(item) do
            updated = ApprovalSession.advance(item)
            update_session_projection(value, updated)
          else
            value
          end

        {Map.put(reasons, item.id, {item, reason}), value}
      end)

    {value, approval_closure_events(reasons)}
  end

  defp update_session_projection(%{id: id, session: _} = value, %{id: id, session: session}),
    do: %{value | session: session}

  defp update_session_projection(value, _item), do: value
end
