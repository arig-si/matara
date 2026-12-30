defmodule MataraWeb.Work.WorkOrderLive.Data.Source do
  @moduledoc false

  alias Matara.CrossContext
  alias Matara.Revisions
  alias Matara.Work
  alias MataraWeb.ReturnFiles
  alias MataraWeb.Work.WorkOrderLive.Data.EventFacts

  def load(scope, view, selected_work_item_id) do
    id = to_string(view.id)
    item_views = view.work_items
    ask_views = view.asks
    entries = history(scope, id)

    topology = Revisions.revision_topology(view.revision_id)
    events = Enum.map(entries, &event/1)
    blocks = EventFacts.blocks(events)
    items = Enum.map(item_views, &item/1)
    asks = Enum.map(ask_views, &ask(&1, scope))
    order = order(view, items)
    stretches = EventFacts.stretches(events)
    root = Enum.find(items, &(&1.id == order.root_item_id))

    %{
      order: order,
      floor: topology.floor,
      station_names: topology.names,
      items: items,
      root: root,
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
      lines: %{},
      ask_log: EventFacts.ask_log(events),
      send_backs: EventFacts.send_backs(events),
      push_backs: EventFacts.push_backs(events, order.root_item_id),
      blocks: blocks,
      deliveries: EventFacts.deliveries(events, order.root_item_id),
      files: root_files(scope, view.id, root),
      selected: selected(items, selected_work_item_id)
    }
  end

  defp root_files(scope, order_id, %{state: state, attempt: attempt})
       when state in ["accepted", "in_review"] do
    scope
    |> Work.returned_root_files(order_id, attempt)
    |> Enum.map(&ReturnFiles.props(order_id, &1))
  end

  defp root_files(_scope, _order_id, _root), do: []

  def put_timesheets(source, timesheets),
    do: %{source | lines: Map.new(timesheets, &{to_string(&1.work_item_id), &1.lines})}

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
      blocked: not is_nil(blocker),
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
      to_state: Map.get(entry, :to_state),
      detail: entry.detail,
      reason: body(Map.get(entry, :reason_text)),
      reasons: body(Map.get(entry, :reasons_text)),
      reply: body(Map.get(entry, :reply_text)),
      result: body(Map.get(entry, :result_text))
    }
  end

  defp selected(items, id) when is_binary(id), do: Enum.find(items, &(&1.id == id))
  defp selected(_items, _id), do: nil

  defp history(scope, id), do: CrossContext.get_work_order_history!(scope, id)
end
