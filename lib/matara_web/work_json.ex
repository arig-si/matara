defmodule MataraWeb.WorkJson do
  @moduledoc """
  The wire shapes of Work, as REST, the MCP servers and the screens show them,
  built from the views of `Matara.Work`.

  Ids are the prefixed ids of Work: `wo_` for a Work Order, `wi_` for a Work
  Item, `ask_` for an Ask and `blk_` for a Blocker. The fields keep the names they had before the
  views: `order_id`, `item_id`, `root_item_id`.
  """

  alias Matara.Runtime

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

  def body(%{body: body}), do: body
  def body(_text), do: nil

  def id(nil), do: nil
  def id(id), do: to_string(id)
end
