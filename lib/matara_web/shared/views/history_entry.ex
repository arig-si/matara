defmodule MataraWeb.Shared.Views.HistoryEntry do
  @moduledoc """
  The wire shape of an entry of the history of a Work Order.
  """

  import MataraWeb.Shared.Views.Body
  import MataraWeb.Shared.Views.Id

  def show(entry) do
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
      detail: detail(entry.detail)
    }
  end

  defp detail(%{"attachments" => _} = detail) do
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

  defp detail(detail), do: detail
end
