defmodule Matara.Inbox.Wording do
  @moduledoc false

  alias Matara.Inbox.Projection

  def batch([]), do: "Nothing new."

  def batch(entries) do
    Enum.map_join(Enum.with_index(entries, 1), "", fn {%{text: text}, index} ->
      "\n\n#{index}. #{text}"
    end)
    |> then(&"#{length(entries)} new, oldest first:#{&1}")
  end

  def entry(event, station) do
    %{seq: event.seq, text: describe(event.kind, event.actor["name"] || "", event, station)}
  end

  defp describe("question_asked", actor, event, _station) do
    d = event.detail
    id = d["question_id"] || ""
    waiting = if d["wait"], do: " (they are waiting for your answer)", else: ""

    forwarded =
      if d["regarding_id"], do: "\n(forwarded, regarding Question #{d["regarding_id"]})", else: ""

    "Question #{id} from #{actor} about Work Item #{event.item_id}#{waiting}:\n#{d["text"]}" <>
      forwarded <> "\nAnswer it with answer(question_id: \"#{id}\", answer)."
  end

  defp describe("question_answered", actor, %{detail: d}, _station),
    do: "Answer to your Question #{d["question_id"]}, from #{actor}:\n#{d["answer"]}"

  defp describe("rejected", actor, %{detail: d}, _station),
    do: "Your result was rejected by #{actor}. Reason:\n#{d["reason"]}"

  defp describe("returned", actor, %{item_id: id, detail: d}, _station),
    do:
      "Result returned by #{actor} for Work Item #{id}. Use accept(item_id) or reject(item_id, reason).\n#{d["result"]}"

  defp describe("budget_changed", actor, %{detail: d}, _station),
    do:
      "Your budget changed from #{money(d["old_nano"])} to #{money(d["new_nano"])} (by #{actor})."

  defp describe("pushed_back", actor, %{item_id: id, detail: d}, _station) do
    "#{actor} pushed back on Work Item #{id} (round #{d["round"] || 0} of #{d["rounds"] || 0}). Its reasons:\n#{d["reasons"]}\n" <>
      "Reply with amend_work_item(item_id: \"#{id}\", reply, title?, request?, acceptance?), changing the item or keeping it as it is."
  end

  defp describe("committed", actor, %{item_id: id, detail: d}, _station),
    do:
      "#{actor} committed to Work Item #{id}. Its understanding:\n#{d["understanding"]}\nNothing needs acknowledging."

  defp describe("amended", actor, %{detail: d} = event, _station) do
    pushed_back =
      if event.from_state == "pushed_back", do: ", a reply to your push back", else: ""

    rounds =
      if d["rounds_reset"],
        do: ", amended after you committed: it is back in handoff with fresh rounds of push back",
        else: ""

    changes =
      for field <- ~w(title request acceptance),
          %{"new" => value} <- [get_in(d, ["changes", field])] do
        "\nNew #{field}:\n#{value}"
      end

    "Your item was amended by #{actor}#{pushed_back}#{rounds}:\n#{d["reply"]}" <>
      if(changes == [], do: "\nThe item is unchanged.", else: Enum.join(changes)) <>
      "\nReview it again, then commit_work_item or push_back."
  end

  defp describe("cancelled", actor, %{item_id: id, detail: d} = event, station) do
    head =
      if Projection.by_supplier?(event, station),
        do: "You cancelled Work Item #{id}.",
        else: "Work Item #{id} was cancelled by #{actor}."

    reason = d["reason"] || ""

    reason =
      if String.trim(reason) == "", do: " No reason was given.", else: " Reason:\n#{reason}"

    head <>
      reason <>
      "\nIt and every item below it that was not accepted are gone: expect no result from them, and do not wait for them."
  end

  defp describe("wanted_changed", _actor, %{item_id: id, detail: d}, _station) do
    cause =
      case d["reason"] do
        "held_image_incompatible" -> "The Runtime rejected the Station image for Work Item #{id}"
        "held_crashes" -> "The Station supplying Work Item #{id} kept crashing on it"
        _ -> "The Station supplying Work Item #{id} gave up on it"
      end

    "#{cause}, and it is on hold until you decide. Why:\n#{d["reason_text"]}\n" <>
      "retry(item_id: \"#{id}\", reason?) asks for it to be started again as it is; " <>
      "amend_work_item(item_id: \"#{id}\", reply, title?, request?, acceptance?) changes it first and sends it back to handoff; " <>
      "cancel(item_id: \"#{id}\", reason?) drops it. (reject is only for a result it returned.)"
  end

  defp money(value) when is_integer(value), do: Matara.Money.format(value)

  defp money(value) when is_binary(value) do
    case Integer.parse(value) do
      {value, ""} -> money(value)
      _ -> "an unknown amount"
    end
  end

  defp money(_value), do: "an unknown amount"
end
