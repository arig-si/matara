defmodule MataraWeb.Work.WorkOrderLive.Data.WorkItem do
  @moduledoc false

  alias MataraWeb.Work.WorkOrderLive.Data.Attachment
  alias MataraWeb.Work.WorkOrderLive.Data.Blocked
  alias MataraWeb.Work.WorkOrderLive.Data.Pause

  @worker_lifecycle %{
    "worker_assigned" => :worker_assigned,
    "worker_started" => :worker_started,
    "worker_gone" => :worker_gone
  }

  def build(%{selected: nil}), do: nil

  def build(%{selected: item, station_names: names, floor: floor} = source) do
    stretches = Map.get(source.stretches, item.id, %{states: [], ended_at: nil})
    now = DateTime.utc_now()
    finish = stretches.ended_at || now
    lines = Map.get(source.lines, item.id, [])
    turns = of_kind(lines, :turn)
    waits = of_kind(lines, :workbench_wait)

    %{
      id: item.id,
      title: item.title,
      state: item.state,
      worker_state: item.worker_state,
      station: Map.get(names, item.station_id),
      request: item.request,
      result: item.result,
      attachments: for(a <- item.attachments, do: Attachment.link(a, floor)),
      returned_attachments: for(a <- item.returned_attachments, do: Attachment.link(a, floor)),
      spent_nano: item.spent_nano,
      budget_nano: item.budget_nano,
      blocker: blocker(item, source),
      paused_at: item.state == "paused" && Pause.paused_at(source, item.id),
      took_seconds: took(stretches, finish),
      worked_seconds: sum(turns, finish),
      turns: length(turns),
      waited_for_workbench_seconds: if(waits != [], do: sum(waits, finish)),
      waited_to_start_seconds:
        sum(for(%{state: "in_handoff"} = s <- stretches.states, do: s), finish),
      waited_for_review_seconds:
        sum(for(%{state: "in_review"} = s <- stretches.states, do: s), finish),
      happenings: happenings(item, source, waits, stretches.ended_at, finish)
    }
  end

  defp blocker(item, source) do
    if Blocked.blocked?(item) do
      current = source |> Blocked.stretches(item.id) |> Enum.find(&is_nil(&1.to))

      %{
        since: current && current.from,
        kind: Blocked.reason_text(item.blocker_reason),
        detail: item.blocker_detail
      }
    end
  end

  defp took(%{states: [%{from: from} | _]}, finish), do: DateTime.diff(finish, from, :second)
  defp took(_stretches, _finish), do: 0

  defp sum(stretches, finish),
    do: stretches |> Enum.map(&DateTime.diff(&1.to || finish, &1.from, :second)) |> Enum.sum()

  defp of_kind(lines, kind) do
    for %{kind: ^kind} = line <- lines,
        do: %{from: line.started_at, to: line.ended_at, reason: line.reason}
  end

  defp happenings(item, source, waits, ended_at, finish) do
    asks =
      for ask <- source.asks, ask.item_id == item.id, entry <- ask_entries(ask, source), do: entry

    send_backs =
      for %{at: at, by: by, text: text} <- Map.get(source.send_backs, item.id, []),
          do: %{kind: :send_back, at: at, by: by, text: text}

    workbench_waits =
      for %{from: from, to: to, reason: reason} <- waits,
          do: %{
            kind: :workbench_wait,
            at: from,
            seconds: DateTime.diff(to || finish, from, :second),
            open?: is_nil(to || ended_at),
            text: capitalize(reason)
          }

    Enum.sort_by(
      worker_lifecycle(item, source) ++ asks ++ send_backs ++ workbench_waits,
      &DateTime.to_unix(&1.at, :microsecond)
    )
  end

  defp worker_lifecycle(item, source) do
    for %{work_item_id: id, kind: kind} = event <- source.events,
        id == item.id,
        happening = @worker_lifecycle[kind],
        do: %{kind: happening, at: event.at, text: event.detail["reason"]}
  end

  defp capitalize(text) do
    {first, rest} = String.split_at(text, 1)
    String.upcase(first) <> rest
  end

  defp ask_entries(ask, source) do
    log = Map.get(source.ask_log, ask.id, %{})

    asked =
      for at <- List.wrap(log[:asked_at]),
          do: %{
            kind: :asked,
            at: at,
            by: log[:asked_by],
            to: recipient(ask.asked_to, source.station_names),
            text: ask.text
          }

    closed =
      for at <- List.wrap(log[:closed_at]) do
        case ask.state do
          "answered" -> %{kind: :answered, at: at, by: log[:closed_by], text: ask.answer}
          _ -> %{kind: :closed, at: at, by: log[:closed_by], text: nil}
        end
      end

    asked ++ closed
  end

  defp recipient(%{kind: "user"}, _names), do: "you"
  defp recipient(%{kind: "station", id: id}, names), do: Map.get(names, id)
end
