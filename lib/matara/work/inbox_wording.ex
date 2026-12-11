defmodule Matara.Work.InboxWording do
  @moduledoc false

  alias Matara.Money
  alias Matara.Work.Events.AskAnswered
  alias Matara.Work.Events.AskAsked
  alias Matara.Work.Events.BlockerRaised
  alias Matara.Work.Events.WorkItemAmended
  alias Matara.Work.Events.WorkItemBudgetChanged
  alias Matara.Work.Events.WorkItemCancelled
  alias Matara.Work.Events.WorkItemCommitted
  alias Matara.Work.Events.WorkItemPushedBack
  alias Matara.Work.Events.WorkItemRejected
  alias Matara.Work.Events.WorkItemReturned

  def batch([]), do: "Nothing new."

  def batch(entries) do
    entries
    |> Enum.with_index(1)
    |> Enum.map_join("", fn {%{text: text}, index} -> "\n\n#{index}. #{text}" end)
    |> then(&"#{length(entries)} new, oldest first:#{&1}")
  end

  def text(%{event: event, actor: actor} = entry, names, texts),
    do: describe(event, actor_name(actor, names), &Map.get(texts, &1), entry)

  defp actor_name(:you, _names), do: :you
  defp actor_name(actor, names), do: Map.get(names, actor) || ""

  defp describe(%AskAsked{} = event, actor, text, _entry) do
    waiting = if event.wait, do: " (they are waiting for your answer)", else: ""

    regarding =
      if event.regarding_id,
        do: "\n(regarding Ask #{event.regarding_id})",
        else: ""

    "Ask #{event.ask_id} from #{actor} about Work Item #{event.work_item_id}#{waiting}:\n#{text.(event.text_id)}" <>
      regarding <> "\nAnswer it with answer(ask_id: \"#{event.ask_id}\", answer)."
  end

  defp describe(%AskAnswered{} = event, actor, text, _entry),
    do: "Answer to your Ask #{event.ask_id}, from #{actor}:\n#{text.(event.answer_text_id)}"

  defp describe(%WorkItemRejected{} = event, actor, text, _entry),
    do: "Your result was rejected by #{actor}. Reason:\n#{text.(event.reason_text_id)}"

  defp describe(%WorkItemReturned{} = event, actor, text, _entry),
    do:
      "Result returned by #{actor} for Work Item #{event.work_item_id}. Use accept(item_id) or reject(item_id, reason).\n#{text.(event.result_text_id)}"

  defp describe(%WorkItemBudgetChanged{} = event, actor, _text, _entry),
    do:
      "Your budget changed from #{Money.format(event.old_nano)} to #{Money.format(event.new_nano)} (by #{actor})."

  defp describe(%WorkItemPushedBack{work_item_id: id} = event, actor, text, _entry) do
    "#{actor} pushed back on Work Item #{id} (round #{event.round} of #{event.rounds}). Its reasons:\n#{text.(event.reasons_text_id)}\n" <>
      "Reply with amend_work_item(item_id: \"#{id}\", reply, title?, request?, acceptance?), changing the item or keeping it as it is."
  end

  defp describe(%WorkItemCommitted{} = event, actor, text, _entry),
    do:
      "#{actor} committed to Work Item #{event.work_item_id}. Its understanding:\n#{text.(event.understanding_text_id)}\nNothing needs acknowledging."

  defp describe(%WorkItemAmended{} = event, actor, text, entry) do
    pushed_back = if entry.from_state == :pushed_back, do: ", a reply to your push back", else: ""

    rounds =
      if event.rounds_reset,
        do: ", amended after you committed: it is back in handoff with fresh rounds of push back",
        else: ""

    changes =
      for {field, value} <- [
            title: event.title,
            request: text.(event.request_text_id),
            acceptance: text.(event.acceptance_text_id)
          ],
          not is_nil(value),
          do: "\nNew #{field}:\n#{value}"

    "Your item was amended by #{actor}#{pushed_back}#{rounds}:\n#{text.(event.reply_text_id)}" <>
      if(changes == [], do: "\nThe item is unchanged.", else: Enum.join(changes)) <>
      "\nReview it again, then commit_work_item or push_back."
  end

  defp describe(%WorkItemCancelled{work_item_id: id} = event, actor, text, _entry) do
    head =
      if actor == :you,
        do: "You cancelled Work Item #{id}.",
        else: "Work Item #{id} was cancelled by #{actor}."

    reason = text.(event.reason_text_id)

    reason =
      if String.trim(reason || "") == "",
        do: " No reason was given.",
        else: " Reason:\n#{reason}"

    head <>
      reason <>
      "\nIt and every item below it that was not accepted are gone: expect no result from them, and do not wait for them."
  end

  defp describe(%BlockerRaised{work_item_id: id} = event, _actor, _text, _entry) do
    cause =
      case event.reason do
        "image_incompatible" -> "The Runtime rejected the Station image for Work Item #{id}"
        "crashes" -> "The Station supplying Work Item #{id} kept crashing on it"
        "not_responding" -> "The Station supplying Work Item #{id} stopped responding on it"
        "gave_up" -> "The Station supplying Work Item #{id} gave up on it"
        reason -> "The Worker of Work Item #{id} is blocked (#{reason})"
      end

    "#{cause}, and it raised a Blocker that stays open until it is cleared. Why:\n#{event.detail}\n" <>
      "retry(item_id: \"#{id}\", reason?) clears the Runtime's Blocker and starts it again as it is; " <>
      "amend_work_item(item_id: \"#{id}\", reply, title?, request?, acceptance?) changes it first and sends it back to handoff; " <>
      "cancel(item_id: \"#{id}\", reason?) drops it. (reject is only for a result it returned.)"
  end
end
