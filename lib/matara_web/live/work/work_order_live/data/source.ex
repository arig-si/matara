defmodule MataraWeb.Work.WorkOrderLive.Data.Source do
  @moduledoc false

  alias Matara.CrossContext
  alias Matara.Revisions
  alias Matara.Runtime
  alias Matara.Work
  alias MataraWeb.Work.WorkOrderLive.Data.EventFacts

  @page %{"limit" => 100}

  def load(scope, work_order_id, selected_work_item_id) do
    with {:ok, view} <- work_order(scope, work_order_id),
         id = to_string(view.id),
         {:ok, item_views} <- all(&Work.list_work_items(scope, id, &1)),
         {:ok, ask_views} <- all(&Work.list_asks(scope, id, &1)),
         {:ok, entries} <- history(scope, id) do
      topology = Revisions.revision_topology(view.revision_id)
      events = Enum.map(entries, &event/1)
      blocks = EventFacts.blocks(events)
      items = Enum.map(item_views, &item/1)
      asks = Enum.map(ask_views, &ask(&1, scope))
      order = order(view, items)
      runs = item_views |> Enum.map(& &1.id) |> Runtime.current_runs()
      stretches = events |> EventFacts.stretches() |> put_working(item_views, runs)

      {:ok,
       %{
         order: order,
         floor: topology.floor,
         station_names: topology.names,
         items: items,
         root: Enum.find(items, &(&1.id == order.root_item_id)),
         asks: asks,
         actionable?:
           Bodyguard.permit?(Work, :change_budget, scope, %{
             id: order.root_item_id,
             parent_id: nil
           }),
         open_customer_asks:
           for(
             ask <- asks,
             ask.state == "open" and ask.addressed?,
             do: ask
           ),
         events: events,
         stretches: stretches,
         ask_log: EventFacts.ask_log(events),
         send_backs: EventFacts.send_backs(events),
         push_backs: EventFacts.push_backs(events, order.root_item_id),
         blocks: blocks,
         deliveries: EventFacts.deliveries(events, order.root_item_id),
         selected: selected(items, selected_work_item_id)
       }}
    else
      _ -> {:error, :not_found}
    end
  end

  # A screen that is already open keeps its page when a read stops finding the Work Order.
  defp work_order(scope, id) do
    {:ok, Work.get_work_order!(scope, id)}
  rescue
    Ecto.NoResultsError -> {:error, :not_found}
  end

  defp order(view, items) do
    root = Enum.find(items, &(&1.id == to_string(view.root_work_item_id)))

    %{
      id: to_string(view.id),
      revision_id: view.revision_id,
      root_item_id: root.id,
      submitted_by_user_id: view.submitted_by_user_id,
      title: root.title,
      state: root.state,
      spent_nano: root.spent_nano,
      budget_nano: root.budget_nano
    }
  end

  defp item(view) do
    blocker = List.first(view.blockers)

    %{
      id: to_string(view.id),
      parent_id: view.parent_id && to_string(view.parent_id),
      station_id: view.station_id,
      title: view.title,
      state: view.state,
      attempt: view.attempt,
      request: body(view.request_text),
      commitment: body(view.commitment_text),
      result: body(view.result_text),
      attachments: attachments(view, "input", 1),
      returned_attachments: attachments(view, "returned", view.returned_attempt),
      budget_nano: view.budget_nano,
      spent_nano: view.spent_nano,
      own_spend_nano: view.own_spend_nano,
      blocked: not is_nil(blocker),
      blocker_reason: blocker && blocker.reason,
      blocker_detail: blocker && blocker.detail
    }
  end

  defp body(nil), do: nil
  defp body(text), do: text.body

  defp attachments(view, kind, attempt) do
    for attachment <- view.attachments,
        attachment.kind == kind and attachment.attempt == attempt,
        do: %{
          "label" => attachment.label,
          "url" => attachment.url,
          "file_sha256" => attachment.file_sha256
        }
  end

  defp ask(view, scope) do
    %{
      addressed?: Work.ask_addressed_to?(view, scope),
      id: to_string(view.id),
      item_id: to_string(view.work_item_id),
      asking_item_id: to_string(view.asking_work_item_id),
      asking_station_id: view.asking_station_id,
      asked_to: %{kind: to_string(view.asked_to_kind), id: view.asked_to_id},
      regarding_id: view.regarding_id && to_string(view.regarding_id),
      state: to_string(view.state),
      wait: view.wait,
      text: body(view.text),
      answer: body(view.answer_text),
      asked_at: view.asked_at,
      answered_at: view.answered_at
    }
  end

  defp event(entry) do
    %{
      seq: entry.seq,
      at: entry.at,
      kind: entry.kind,
      work_item_id: to_string(entry.work_item_id),
      actor: entry.actor,
      to_state: entry.to_state,
      detail: entry.detail,
      reason: body(entry.reason_text),
      reasons: body(entry.reasons_text),
      reply: body(entry.reply_text),
      result: body(entry.result_text)
    }
  end

  defp put_working(stretches, item_views, runs) do
    for view <- item_views, reduce: stretches do
      acc ->
        id = to_string(view.id)

        case {Map.get(acc, id), working_since(runs[view.id])} do
          {%{ended_at: nil} = item, %DateTime{} = since} ->
            if Work.work_item_ended?(view),
              do: acc,
              else: Map.put(acc, id, %{item | working: item.working ++ [%{from: since, to: nil}]})

          _ ->
            acc
        end
    end
  end

  defp working_since(%{session: %{"status" => "working", "since" => since}}) do
    case DateTime.from_iso8601(since) do
      {:ok, at, _offset} -> at
      _ -> nil
    end
  end

  defp working_since(_run), do: nil

  defp selected(items, id) when is_binary(id), do: Enum.find(items, &(&1.id == id))
  defp selected(_items, _id), do: nil

  defp history(scope, id),
    do: all(&CrossContext.list_history(scope, id, Map.put(&1, "order", "asc")))

  defp all(list) do
    result =
      Enum.reduce_while(Stream.cycle([nil]), {@page, []}, fn _, {params, acc} ->
        case list.(params) do
          {:ok, page} ->
            acc = [page.data | acc]

            case page.next_after do
              nil -> {:halt, {:ok, acc}}
              after_ -> {:cont, {Map.put(@page, "after", after_), acc}}
            end

          {:error, _} = error ->
            {:halt, error}
        end
      end)

    with {:ok, pages} <- result, do: {:ok, pages |> Enum.reverse() |> Enum.concat()}
  end
end
