defmodule MataraWeb.WorkJson do
  @moduledoc """
  The wire shapes of Work, as REST, the MCP servers and the screens show them,
  built from the views of `Matara.Work`.

  Ids are the prefixed ids of Work: `wo_` for a Work Order, `wi_` for a Work
  Item, `ask_` for an Ask and `blk_` for a Blocker. The fields keep the names they had before the
  views: `order_id`, `item_id`, `root_item_id`.
  """

  alias Matara.CrossContext.WorkItemStatus
  alias Matara.Runtime

  def work_order(work_order) do
    root = work_order.root_work_item

    %{
      id: id(work_order.id),
      revision_id: work_order.revision_id,
      floor_id: work_order.floor_id,
      root_item_id: id(work_order.root_work_item_id),
      title: root.title,
      created_at: root.created_at,
      submitted_by: %{kind: "user", id: work_order.submitted_by_user_id},
      state: root.state,
      blocked: blockers(root) != [],
      budget_nano: root.budget_nano,
      spent_nano: root.spent_nano,
      customer_id: work_order.customer_id,
      due_on: work_order.due_on
    }
  end

  def work_order_detail({work_order, approval_waiting}) do
    root = work_order.root_work_item

    work_order
    |> work_order()
    |> Map.merge(%{
      request: body(root.request_text),
      acceptance: body(root.acceptance_text),
      approval_waiting: approval_waiting
    })
  end

  def work_item(item, run \\ nil) do
    %{
      id: id(item.id),
      order_id: id(item.work_order_id),
      parent_id: id(item.parent_id),
      station_id: item.station_id,
      customer_station_id: item.customer_station_id,
      title: item.title,
      acceptance: body(item.acceptance_text),
      profile: item.profile,
      budget_nano: item.budget_nano,
      own_spend_nano: item.own_spend_nano,
      spent_nano: item.spent_nano,
      state: item.state,
      attempt: item.attempt,
      push_back_count: item.push_back_count,
      returned_attempt: item.returned_attempt,
      commitment: body(item.commitment_text),
      result: body(item.result_text),
      attachments: attachments(item, "input", 1),
      returned_attachments: attachments(item, "returned", item.returned_attempt),
      blockers: blockers(item),
      run: run && item_run(run, item)
    }
  end

  defp item_run(run, item) do
    %{
      number: run.run,
      state: run.state,
      session: run.session,
      heard: run.heard,
      not_responding: not_responding(run, item),
      silences: run.not_responding_count,
      parked_since: Runtime.parked_since(run)
    }
  end

  def work_item_list_entry(%WorkItemStatus{
        item: item,
        run: run,
        approval_waiting: approval_waiting
      }) do
    item
    |> work_item_with_setup_output(run)
    |> Map.merge(%{
      created_at: item.created_at,
      state_changed_at: item.state_changed_at,
      approval_waiting: approval_waiting
    })
  end

  def work_item_detail(%WorkItemStatus{item: item, run: run, approval_waiting: approval_waiting}) do
    item
    |> work_item_with_setup_output(run)
    |> Map.merge(%{request: body(item.request_text), approval_waiting: approval_waiting})
  end

  defp work_item_with_setup_output(item, run),
    do: Map.put(work_item(item, run), :setup_output, setup_output(item, run))

  def child(item) do
    %{
      id: id(item.id),
      parent_id: id(item.parent_id),
      station_id: item.station_id,
      title: item.title,
      state: item.state,
      budget_nano: item.budget_nano,
      spent_nano: item.spent_nano
    }
  end

  def runner(%{} = run) do
    %{
      work_item_id: id(run.id),
      run: run.run,
      heard: run.heard,
      parked_since: Runtime.parked_since(run),
      state: run.state,
      session: run.session,
      blocker: run.blocker,
      silences: run.not_responding_count
    }
  end

  def blocker(blocker) do
    %{
      id: id(blocker.id),
      item_id: id(blocker.work_item_id),
      reason: blocker.reason,
      detail: blocker.detail,
      raised_by: blocker.raised_by,
      raised_at: blocker.raised_at,
      cleared_at: blocker.cleared_at
    }
  end

  def ask(ask) do
    %{
      id: id(ask.id),
      item_id: id(ask.work_item_id),
      asking_station_id: ask.asking_station_id,
      asked_to: recipient(ask),
      text: body(ask.text),
      wait: ask.wait,
      regarding_id: id(ask.regarding_id),
      state: to_string(ask.state),
      answer: body(ask.answer_text),
      answered_by: answered_by(ask),
      answered_at: ask.answered_at
    }
  end

  def recipient(ask) do
    %{kind: to_string(ask.asked_to_kind), id: ask.asked_to_id}
  end

  defp answered_by(%{state: :answered, answered_by_user_id: user_id}) when is_binary(user_id),
    do: %{kind: "user", id: user_id}

  defp answered_by(%{state: :answered} = ask), do: recipient(ask)
  defp answered_by(_ask), do: nil

  def history_entry(entry) do
    %{
      id: entry.seq,
      seq: entry.seq,
      at: entry.at,
      kind: entry.kind,
      actor: entry.actor,
      work_order_id: id(entry.work_order_id),
      work_item_id: id(entry.work_item_id),
      target_station_id: entry.detail["target_station_id"] || entry.detail["station_id"],
      from_state: entry.from_state,
      to_state: entry.to_state,
      attempt: entry.detail["attempt"] || 1,
      ask_text: body(entry.ask_text),
      answer: body(entry.answer_text),
      reason: body(entry.reason_text),
      reasons: body(entry.reasons_text),
      reply: body(entry.reply_text),
      request: body(entry.request_text),
      acceptance: body(entry.acceptance_text),
      result: body(entry.result_text),
      understanding: body(entry.understanding_text),
      detail: history_detail(entry.detail)
    }
  end

  defp history_detail(%{"attachments" => _} = detail) do
    attachments =
      Enum.map(detail["attachments"] ++ Map.get(detail, "bundles", []), fn attachment ->
        case attachment do
          %{"file_sha256" => sha256} when is_binary(sha256) ->
            %{label: attachment["label"], url: nil, file: %{sha256: sha256}}

          _ ->
            %{label: attachment["label"], url: attachment["url"], file: nil}
        end
      end)

    detail |> Map.delete("bundles") |> Map.put("attachments", attachments)
  end

  defp history_detail(detail), do: detail

  def runner_work_item(view) do
    view
    |> Map.drop([:work_order_id, :unread])
    |> Map.merge(%{
      work_item_id: id(view.work_item_id),
      order_id: id(view.work_order_id),
      pending: view.unread
    })
  end

  defp attachments(item, kind, attempt) do
    for attachment <- loaded(item.attachments) || [],
        attachment.kind == kind and attachment.attempt == attempt do
      if attachment.file_sha256,
        do: %{label: attachment.label, file_sha256: attachment.file_sha256},
        else: %{label: attachment.label, url: attachment.url}
    end
  end

  defp not_responding(%{not_responding_count: count} = run, item) when count > 0 do
    heard_at = run.heard && run.heard["at"]
    %{since: heard_at || item.state_changed_at, run: run.run, heard_at: heard_at}
  end

  defp not_responding(_run, _item), do: nil

  defp setup_output(%{state: state}, %{blocker: %{"reason" => "gave_up"}} = run)
       when state in ["in_handoff", "in_work"], do: Runtime.setup_output(run)

  defp setup_output(_item, _run), do: nil

  defp blockers(item), do: Enum.map(loaded(item.blockers) || [], &blocker/1)

  defp loaded(%Ecto.Association.NotLoaded{}), do: nil
  defp loaded(value), do: value

  def body(%{body: body}), do: body
  def body(_text), do: nil

  def id(nil), do: nil
  def id(id), do: to_string(id)
end
