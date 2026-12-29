defmodule Matara.LlmWorkers.InboxMessages do
  @moduledoc "Formats the inbox entries of a Work Item as text for an LLM Worker."

  alias Matara.Money

  def combine([], _names), do: "Nothing new."

  def combine(entries, names) do
    entries
    |> Enum.with_index(1)
    |> Enum.map_join("", fn {entry, index} -> "\n\n#{index}. #{message(entry, names)}" end)
    |> then(&"#{length(entries)} new, oldest first:#{&1}")
  end

  def message(%{actor: actor} = entry, names), do: describe(entry, actor_name(actor, names))

  defp body(nil), do: nil
  defp body(text), do: text.body

  defp actor_name(nil, _names), do: ""
  defp actor_name(:you, _names), do: :you

  defp actor_name({:station, _id} = actor, names),
    do: Map.get(names, actor) || "[a deleted station]"

  defp actor_name({:user, _id} = actor, names), do: Map.get(names, actor) || "[a deleted user]"

  defp describe(%{kind: :ask_asked, detail: detail} = entry, actor) do
    ask_id = detail["ask_id"]
    waiting = if detail["wait"], do: " (they are waiting for your answer)", else: ""

    regarding =
      if detail["regarding_id"],
        do: "\n(regarding Ask #{detail["regarding_id"]})",
        else: ""

    "Ask #{ask_id} from #{actor} about Work Item #{detail["work_item_id"]}#{waiting}:\n#{entry.ask_text.body}" <>
      regarding <> "\nAnswer it with answer(ask_id: \"#{ask_id}\", answer)."
  end

  defp describe(%{kind: :ask_answered, detail: detail} = entry, actor),
    do: "Answer to your Ask #{detail["ask_id"]}, from #{actor}:\n#{entry.answer_text.body}"

  defp describe(%{kind: :rejected} = entry, actor),
    do: "Your result was rejected by #{actor}. Reason:\n#{entry.reason_text.body}"

  defp describe(%{kind: :returned, detail: detail} = entry, actor),
    do:
      "Result returned by #{actor} for Work Item #{detail["work_item_id"]}. Use accept(work_item_id) or reject(work_item_id, reason).\n#{entry.result_text.body}"

  defp describe(%{kind: :budget_changed, detail: detail}, actor),
    do:
      "Your budget changed from #{Money.format(detail["old_nano"])} to #{Money.format(detail["new_nano"])} (by #{actor})."

  defp describe(%{kind: :pushed_back, detail: detail} = entry, actor) do
    id = detail["work_item_id"]

    "#{actor} pushed back on Work Item #{id} (round #{detail["round"]} of #{detail["rounds"]}). Its reasons:\n#{entry.reasons_text.body}\n" <>
      "Reply with amend_work_item(work_item_id: \"#{id}\", reply, title?, request?, acceptance?), changing the item or keeping it as it is."
  end

  defp describe(%{kind: :committed, detail: detail} = entry, actor),
    do:
      "#{actor} committed to Work Item #{detail["work_item_id"]}. Its understanding:\n#{entry.understanding_text.body}\nNothing needs acknowledging."

  defp describe(%{kind: :amended, detail: detail} = entry, actor) do
    pushed_back = if entry.from_state == :pushed_back, do: ", a reply to your push back", else: ""

    rounds =
      if detail["rounds_reset"],
        do: ", amended after you committed: it is back in handoff with fresh rounds of push back",
        else: ""

    changes =
      for {field, value} <- [
            title: detail["title"],
            request: body(entry.request_text),
            acceptance: body(entry.acceptance_text)
          ],
          not is_nil(value),
          do: "\nNew #{field}:\n#{value}"

    "Your item was amended by #{actor}#{pushed_back}#{rounds}:\n#{entry.reply_text.body}" <>
      if(changes == [], do: "\nThe item is unchanged.", else: Enum.join(changes)) <>
      "\nReview it again, then commit_work_item or push_back."
  end

  defp describe(%{kind: :cancelled, detail: detail} = entry, actor) do
    id = detail["work_item_id"]

    head =
      if actor == :you,
        do: "You cancelled Work Item #{id}.",
        else: "Work Item #{id} was cancelled by #{actor}."

    reason = body(entry.reason_text)

    reason =
      if String.trim(reason || "") == "",
        do: " No reason was given.",
        else: " Reason:\n#{reason}"

    head <>
      reason <>
      "\nIt and every item below it that was not accepted are gone: expect no result from them, and do not wait for them."
  end

  defp describe(%{kind: :blocker_raised, detail: detail}, _actor) do
    id = detail["work_item_id"]

    "The Worker of Work Item #{id} is blocked (#{detail["reason"]}), and it raised a Blocker " <>
      "that stays open until it is cleared. Why:\n#{detail["detail"]}\n" <>
      "retry(work_item_id: \"#{id}\", reason?) clears the Blocker and starts it again as it is; " <>
      "amend_work_item(work_item_id: \"#{id}\", reply, title?, request?, acceptance?) changes it first and sends it back to handoff; " <>
      "cancel(work_item_id: \"#{id}\", reason?) drops it. (reject is only for a result it returned.)"
  end
end
