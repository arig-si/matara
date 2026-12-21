defmodule Matara.Execution.Prompts do
  @moduledoc "What an agent is told about its Work Item."

  @tools_server "matara"

  def system(view) do
    station = view.station

    Enum.join([
      "You are the Station Worker of the Station #{station.name}#{title(station.title)} on a Matara Floor.",
      line("Your job: ", station.job),
      "\n\nYou supply one Work Item. The first message is its request. Work through the work item tools of the MCP server \"#{@tools_server}\": work_item reads your item, create_work_item sends work to a Station you send to, inbox shows what has arrived, and return_result hands your result to your Customer. When you have created items and are waiting for their results, end your turn: you get a new message when something arrives in your inbox. When you are done, call return_result and end your turn.",
      "\n\nAn Ask can be a question or a direction and stays open until it is answered. Use ask to send an Ask and answer to reply to one.",
      "\n\nHandoff comes first. Before you work on your item, review it: find what is ambiguous and what you would push back on. Then commit to it with commit_work_item, stating your understanding of it, or push back with push_back, giving your reasons. Your Customer replies by amending the item or keeping it as it is, and you review it again. After the item's rounds of push back you can no longer push back: disagree and commit. Do not do the work during handoff; light work to learn what committing takes is fine. Once you commit, your item is in work: go on in the same turn and do the work. No message tells you to start. Your Customer may amend the item later, which sends it back to handoff with fresh rounds of push back. For an item you create you are its Customer: reply to its supplier's push back with amend_work_item.",
      stations(view.stations),
      prompt(station.prompt)
    ])
  end

  def first_prompt(view), do: first_prompt(view, view.state)

  def first_prompt(view, "in_handoff"), do: handoff(view)
  def first_prompt(view, _state), do: view.request <> inputs(view)

  def restarted,
    do:
      "Your agent was restarted: you do not remember what you did before. Before you repeat anything, read the state of your Work Item with the work_item tool, check your inbox, and look at your files. Do not repeat actions already done. Then continue."

  def wake(pending),
    do:
      "Something new is in your inbox (#{pending} pending). Call inbox to read it, then act on it."

  def continue_after(error),
    do:
      "Your last turn ended with an error: #{error}. Continue from where you stopped; do not repeat actions already done."

  defp handoff(view) do
    rounds =
      case max(view.handoff_rounds - view.push_back_round, 0) do
        0 -> "You have no rounds of push back left: commit to it."
        1 -> "You have 1 round of push back."
        n -> "You have #{n} rounds of push back."
      end

    acceptance = if blank?(view.acceptance), do: "(none given)", else: view.acceptance

    "You have a new work item in handoff: #{view.work_item_id}.\nTitle: #{view.title}\n\nRequest:\n#{view.request}\n\nAcceptance check (your Customer will judge your result against this):\n#{acceptance}#{inputs(view)}\n\nReview it, then commit to it with commit_work_item, stating your understanding, or push back with push_back, giving your reasons. #{rounds} Do not do the work before you commit; you may make Asks and create work items to learn what committing takes. Once you have committed, the item is in work: do the work in the same turn."
  end

  defp inputs(%{attachments: []}), do: ""

  defp inputs(%{attachments: attachments}) do
    lines =
      Enum.map_join(attachments, fn
        %{label: label, url: url} -> "\n- #{label}: #{url}"
        %{label: label, file: file} -> "\n- #{label} (#{file.size} bytes, sha256 #{file.sha256})"
      end)

    "\n\nInputs attached to this item:" <>
      lines <>
      "\nA Station further down sees an input only if you attach the same File to the child item you create, so pass inputs on by intent: attach to each child the inputs it needs, and no others, with the `attachments` argument of `create_work_item`: a File input by its `file_sha256` (the sha256 shown above), a link by its `url`."
  end

  defp stations([]), do: "\n\nYou send to no Stations."

  defp stations(stations) do
    "\n\nStations you send to:" <>
      Enum.map_join(stations, fn station ->
        "\n- #{station.name}#{title(station.title)}#{if blank?(station.job), do: "", else: ": " <> station.job}"
      end)
  end

  defp prompt(prompt) do
    if blank?(prompt), do: "", else: "\n\nYour Station's prompt:\n#{prompt}"
  end

  defp line(label, value), do: if(blank?(value), do: "", else: "\n" <> label <> value)
  defp title(title), do: if(blank?(title), do: "", else: " (#{title})")
  defp blank?(value), do: is_nil(value) or String.trim(value) == ""
end
