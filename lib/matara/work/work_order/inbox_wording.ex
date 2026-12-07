defmodule Matara.Work.WorkOrder.InboxWording do
  @moduledoc """
  Words the entries of a `Matara.Work.WorkOrder.Inbox` for its runner. `names`
  maps an entry's actor, `{:user, id}` or `{:station, id}`, to the name shown.
  """

  alias Matara.Money

  alias Matara.Work.Events.{
    AskAnswered,
    AskAsked,
    WorkItemAmended,
    WorkItemBudgetChanged,
    WorkItemCancelled,
    WorkItemCommitted,
    WorkItemPushedBack,
    WorkItemRejected,
    WorkItemReturned
  }

  def read(entries, pending, paused?, names) do
    entries = Enum.map(entries, &entry(&1, names))
    text = batch(entries)

    text =
      if paused?,
        do:
          text <> "\nThe inbox cursor stays in place while your Work Item is paused for budget.",
        else: text

    %{entries: entries, pending: pending, text: text}
  end

  def entry(%{version: version, event: event, actor: actor} = entry, names),
    do: %{version: version, text: describe(event, actor_name(actor, names), entry)}

  def batch([]), do: "Nothing new."

  def batch(entries) do
    entries
    |> Enum.with_index(1)
    |> Enum.map_join("", fn {%{text: text}, index} -> "\n\n#{index}. #{text}" end)
    |> then(&"#{length(entries)} new, oldest first:#{&1}")
  end

  defp actor_name(:you, _names), do: :you
  defp actor_name(actor, names), do: Map.get(names, actor) || ""

  defp describe(%AskAsked{} = event, actor, _entry) do
    waiting = if event.wait, do: " (they are waiting for your answer)", else: ""

    forwarded =
      if event.regarding_id,
        do: "\n(forwarded, regarding Ask #{event.regarding_id})",
        else: ""

    "Ask #{event.ask_id} from #{actor} about Work Item #{event.work_item_id}#{waiting}:\n#{event.text}" <>
      forwarded <> "\nAnswer it with answer(ask_id: \"#{event.ask_id}\", answer)."
  end

  defp describe(%AskAnswered{} = event, actor, _entry),
    do: "Answer to your Ask #{event.ask_id}, from #{actor}:\n#{event.answer}"

  defp describe(%WorkItemRejected{} = event, actor, _entry),
    do: "Your result was rejected by #{actor}. Reason:\n#{event.reason}"

  defp describe(%WorkItemReturned{} = event, actor, _entry),
    do:
      "Result returned by #{actor} for Work Item #{event.work_item_id}. Use accept(item_id) or reject(item_id, reason).\n#{event.result}"

  defp describe(%WorkItemBudgetChanged{} = event, actor, _entry),
    do:
      "Your budget changed from #{Money.format(event.old_nano)} to #{Money.format(event.new_nano)} (by #{actor})."

  defp describe(%WorkItemPushedBack{work_item_id: id} = event, actor, _entry) do
    "#{actor} pushed back on Work Item #{id} (round #{event.round} of #{event.rounds}). Its reasons:\n#{event.reasons}\n" <>
      "Reply with amend_work_item(item_id: \"#{id}\", reply, title?, request?, acceptance?), changing the item or keeping it as it is."
  end

  defp describe(%WorkItemCommitted{} = event, actor, _entry),
    do:
      "#{actor} committed to Work Item #{event.work_item_id}. Its understanding:\n#{event.understanding}\nNothing needs acknowledging."

  defp describe(%WorkItemAmended{} = event, actor, entry) do
    pushed_back = if entry.from_state == :pushed_back, do: ", a reply to your push back", else: ""

    rounds =
      if event.rounds_reset,
        do: ", amended after you committed: it is back in handoff with fresh rounds of push back",
        else: ""

    changes =
      for field <- [:title, :request, :acceptance],
          value = Map.fetch!(event, field),
          not is_nil(value),
          do: "\nNew #{field}:\n#{value}"

    "Your item was amended by #{actor}#{pushed_back}#{rounds}:\n#{event.reply}" <>
      if(changes == [], do: "\nThe item is unchanged.", else: Enum.join(changes)) <>
      "\nReview it again, then commit_work_item or push_back."
  end

  defp describe(%WorkItemCancelled{work_item_id: id} = event, actor, _entry) do
    head =
      if actor == :you,
        do: "You cancelled Work Item #{id}.",
        else: "Work Item #{id} was cancelled by #{actor}."

    reason =
      if String.trim(event.reason || "") == "",
        do: " No reason was given.",
        else: " Reason:\n#{event.reason}"

    head <>
      reason <>
      "\nIt and every item below it that was not accepted are gone: expect no result from them, and do not wait for them."
  end
end
