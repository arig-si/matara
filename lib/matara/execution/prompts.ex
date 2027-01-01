defmodule Matara.Execution.Prompts do
  @moduledoc "What an agent is told about its Work Item."

  @tools_server "matara"

  def system(view) do
    station = view.station

    Enum.join([
      paragraph([
        "You are the Station Worker of the Station #{station.name}#{title(station.title)} on a Matara Floor."
      ]),
      line("Your job: ", station.job),
      "\n\n" <> work_item_tools(),
      "\n\n" <> asks(),
      "\n\n" <> work_plan(),
      "\n\n" <> handoff_rules(),
      stations(view.stations),
      prompt(station.prompt)
    ])
  end

  defp work_item_tools do
    paragraph([
      "You supply one Work Item.",
      "The first message is its request.",
      "Work through the work item tools of the MCP server \"#{@tools_server}\":",
      "work_item reads your item,",
      "create_work_item sends work to a Station you send to,",
      "inbox shows what has arrived,",
      "and return_result hands your result to your Customer.",
      "When you have created items and are waiting for their results, end your turn:",
      "you get a new message when something arrives in your inbox.",
      "When you are done, call return_result and end your turn."
    ])
  end

  defp asks do
    paragraph([
      "An Ask can be a question or a direction and stays open until it is answered.",
      "Use ask to send an Ask and answer to reply to one."
    ])
  end

  defp work_plan do
    paragraph([
      "You can keep the steps of your work as the Work Parts of a Work Plan.",
      "upsert_work_plan adds and changes them, and get_work_plan reads them.",
      "A Work Part is planned, started, done or cancelled.",
      "Before you call return_result, set every Work Part to done or cancelled.",
      "When you create a Work Item for one of your Work Parts, pass the part's key as work_part.",
      "get_work_plan with a work_item_id reads the Work Plan of a Work Item you sent,",
      "and your Customer can read yours the same way."
    ])
  end

  defp handoff_rules do
    paragraph([
      "Handoff comes first.",
      "Before you work on your item, review it:",
      "find what is ambiguous and what you would push back on.",
      "Then commit to it with commit_work_item, stating your understanding of it,",
      "or push back with push_back, giving your reasons.",
      "Your Customer replies by amending the item or keeping it as it is, and you review it again.",
      "After the item's rounds of push back you can no longer push back: disagree and commit.",
      "Do not do the work during handoff; light work to learn what committing takes is fine.",
      "Once you commit, your item is in work: go on in the same turn and do the work.",
      "No message tells you to start.",
      "Your Customer may amend the item later, which sends it back to handoff with fresh rounds of push back.",
      "For an item you create you are its Customer: reply to its supplier's push back with amend_work_item."
    ])
  end

  def first_prompt(view), do: first_prompt(view, view.state)

  def first_prompt(view, "in_handoff"), do: handoff(view)
  def first_prompt(view, _state), do: view.request <> inputs(view)

  def wake(pending) do
    paragraph([
      "Something new is in your inbox (#{pending} pending).",
      "Call inbox to read it, then act on it."
    ])
  end

  def continue do
    paragraph([
      "Your last turn stopped before it was finished.",
      "Continue where you stopped."
    ])
  end

  def continue_after(error) do
    paragraph([
      "Your last turn ended with an error: #{error}.",
      "Continue from where you stopped; do not repeat actions already done."
    ])
  end

  def nudge(:commit_or_push_back) do
    paragraph([
      "Your turn ended and your work item is still in handoff.",
      "Commit to it with commit_work_item, or push back with push_back."
    ])
  end

  def nudge(:return_result) do
    paragraph([
      "Your turn ended and your work item has no result.",
      "You wait for nothing:",
      "no work item you created is open, no Ask of yours is open and no background task runs.",
      "Go on with the work and call return_result when you are done."
    ])
  end

  def nudge({:reply_to_children, children}) do
    "Your turn ended and work items you created wait for you:" <>
      Enum.map_join(children, &"\n- #{&1.work_item_id} (#{&1.title}) #{reply_to(&1.state)}")
  end

  defp reply_to("pushed_back"), do: "is pushed back: reply with amend_work_item."
  defp reply_to("in_review"), do: "is in review: call accept or reject."

  defp handoff(view) do
    rounds =
      case max(view.handoff_rounds - view.push_back_round, 0) do
        0 -> "You have no rounds of push back left: commit to it."
        1 -> "You have 1 round of push back."
        n -> "You have #{n} rounds of push back."
      end

    acceptance = if blank?(view.acceptance), do: "(none given)", else: view.acceptance

    Enum.join([
      "You have a new work item in handoff: #{view.work_item_id}.\n",
      "Title: #{view.title}\n\n",
      "Request:\n#{view.request}\n\n",
      "Acceptance check (your Customer will judge your result against this):\n",
      acceptance,
      inputs(view),
      "\n\n",
      paragraph([
        "Review it, then commit to it with commit_work_item, stating your understanding,",
        "or push back with push_back, giving your reasons.",
        rounds,
        "Do not do the work before you commit;",
        "you may make Asks and create work items to learn what committing takes.",
        "Once you have committed, the item is in work: do the work in the same turn."
      ])
    ])
  end

  defp inputs(%{attachments: []}), do: ""

  defp inputs(%{attachments: attachments}) do
    lines =
      Enum.map_join(attachments, fn
        %{label: label, url: url} -> "\n- #{label}: #{url}"
        %{label: label, file: file} -> "\n- #{label} (#{file.size} bytes, sha256 #{file.sha256})"
      end)

    parts = [
      "Inputs attached to this item:" <> lines <> "\n" <> pass_on(),
      download(attachments)
    ]

    "\n\n" <> (parts |> Enum.reject(&blank?/1) |> Enum.join("\n\n"))
  end

  defp pass_on do
    paragraph([
      "A Station further down sees an input only if you attach the same File to the child item you create,",
      "so pass inputs on by intent:",
      "attach to each child the inputs it needs, and no others,",
      "with the `attachments` argument of `create_work_item`:",
      "a File input by its `file_sha256` (the sha256 shown above), a link by its `url`."
    ])
  end

  defp download(attachments) do
    if Enum.any?(attachments, &Map.has_key?(&1, :file)) do
      """
      To read a File input, download it by its sha256 and choose the name to save it under:
      curl -fsS -H "Authorization: Bearer $MATARA_TOKEN" -o <name> "$MATARA_URL/worker/v1/files/<sha256>"\
      """
    end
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

  defp paragraph(sentences), do: Enum.join(sentences, " ")
  defp line(label, value), do: if(blank?(value), do: "", else: "\n" <> label <> value)
  defp title(title), do: if(blank?(title), do: "", else: " (#{title})")
  defp blank?(value), do: is_nil(value) or String.trim(value) == ""
end
