defmodule Matara.Work.Wanted do
  @moduledoc false

  alias Matara.Work.{Heartbeat, Item, Question}

  def initial do
    %{
      "value" => "running",
      "question_id" => nil,
      "reason" => nil,
      "detail" => nil,
      "since" => DateTime.utc_now() |> DateTime.to_iso8601(),
      "run" => 0
    }
  end

  def refresh(item, opts) do
    now = DateTime.utc_now() |> DateTime.to_iso8601()
    old_hold = item.held_kind
    old = Map.get(opts, :previous_wanted, item.wanted)
    item = refresh_hold(item, now, opts[:explicit_act] == true)
    {value, question_id, reason, detail} = facts(item)

    changed? =
      old["value"] != value or old["question_id"] != question_id or
        old["reason"] != reason or old["detail"] != detail or old_hold != item.held_kind

    run_changed? = old["run"] != item.wanted["run"]

    wanted = %{
      "value" => value,
      "question_id" => question_id,
      "reason" => reason,
      "detail" => detail,
      "since" => if(changed?, do: now, else: old["since"]),
      "run" => item.wanted["run"]
    }

    updated = %{item | wanted: wanted}

    updated =
      if Item.final?(updated) or updated.held_kind != "gave_up",
        do: %{updated | setup_output_ciphertext: nil},
        else: updated

    event =
      if changed? or run_changed? do
        {"wanted_changed", updated,
         %{
           old: old["value"],
           new: value,
           question_id: question_id,
           old_reason: old["reason"],
           reason: reason,
           reason_text: item.held_detail,
           old_run: old["run"],
           run: wanted["run"],
           actor: :system,
           target_station_id: item.station_id
         }}
      end

    {updated, event}
  end

  defp refresh_hold(item, now, true) do
    baseline = %{"since" => now, "crashes" => crashes(item)}

    wanted =
      if item.held_kind == "image_incompatible" do
        Map.update!(item.wanted, "run", &max(&1, item.actual["run"] + 1))
      else
        item.wanted
      end

    %{
      item
      | held_kind: nil,
        held_detail: nil,
        hold_baseline: baseline,
        silences: 0,
        wanted: wanted
    }
  end

  defp refresh_hold(item, _now, false) do
    count = crashes(item)
    base = Map.get(item.hold_baseline, "crashes", 0)

    item =
      if count < base,
        do: %{item | hold_baseline: Map.put(item.hold_baseline, "crashes", count)},
        else: item

    if Item.final?(item) or item.held_kind, do: item, else: assess_hold(item, count - base)
  end

  defp assess_hold(item, consecutive_crashes) do
    cond do
      gave_up_since_act?(item.session, item.hold_baseline["since"]) ->
        hold(item, "gave_up", item.session["reason"])

      consecutive_crashes >= 3 ->
        hold(item, "crashes", {consecutive_crashes, item.actual["reason"]})

      item.silences >= 3 ->
        hold(item, "not_responding", item.silences)

      true ->
        item
    end
  end

  defp hold(item, kind, facts) do
    %{item | held_kind: kind, held_detail: hold_detail(kind, facts)}
  end

  defp hold_detail("gave_up", reason), do: reason || "the runner gave up"

  defp hold_detail("crashes", {count, reason}) do
    detail = "crashed #{count} times in a row"
    if reason in [nil, ""], do: detail, else: String.slice(detail <> ": " <> reason, 0, 2_000)
  end

  defp hold_detail("not_responding", count) do
    seconds = div(Heartbeat.silent_after(), 1_000)
    "the runner did not respond #{count} times in a row, each time for #{seconds} s or more"
  end

  defp gave_up_since_act?(%{"status" => "gave_up"}, nil), do: true

  defp gave_up_since_act?(%{"status" => "gave_up", "since" => since}, last_act) do
    {:ok, reported_at, _} = DateTime.from_iso8601(since)
    {:ok, acted_at, _} = DateTime.from_iso8601(last_act)
    DateTime.after?(reported_at, acted_at)
  end

  defp gave_up_since_act?(_session, _last_act), do: false

  defp crashes(item), do: (item.actual || %{})["crashes"] || 0

  defp facts(%{state: state}) when state in ["accepted", "cancelled"],
    do: {"stopped", nil, nil, nil}

  defp facts(%{state: state}) when state in ["pushed_back", "in_review"],
    do: {"idle", nil, "customer", nil}

  defp facts(%{state: "paused"}), do: {"idle", nil, "budget", nil}

  defp facts(%{held_kind: kind, held_detail: detail}) when not is_nil(kind),
    do: {"idle", nil, "held_" <> kind, detail}

  defp facts(item) do
    case Question.waited_id(item) do
      nil -> {"running", nil, nil, nil}
      question_id -> {"idle", question_id, "question", nil}
    end
  end
end
