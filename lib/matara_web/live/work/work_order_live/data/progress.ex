defmodule MataraWeb.Work.WorkOrderLive.Data.Progress do
  @moduledoc false

  alias MataraWeb.Work.WorkOrderLive.Data.{Pause, PushedBack, Review}

  @path ["Submitted", "Committed", "In work", "Delivered", "Accepted"]

  def build(%{order: order, items: items} = source) do
    root = Enum.find(items, &(&1.id == order.root_item_id))
    submitted = submitted_text(hd(source.events).at, order.budget_nano)

    if root.state == "cancelled" do
      [
        %{label: "Submitted", status: :done, text: submitted},
        %{label: "Cancelled", status: :stopped}
      ]
    else
      position = position(root.state)

      @path
      |> Enum.with_index()
      |> Enum.map(fn {label, index} -> step(label, index, position) end)
      |> List.update_at(0, &Map.put(&1, :text, submitted))
      |> List.update_at(position, &current(&1, root, source))
      |> List.update_at(position, &stopped(&1, root, source))
      |> add_send_back_round(Map.get(source.send_backs, root.id, []))
      |> add_push_back(root, source)
    end
  end

  defp add_push_back(steps, %{state: "pushed_back"}, source) do
    round = PushedBack.open(source)

    steps
    |> List.update_at(1, &%{label: &1.label, status: :todo})
    |> List.insert_at(1, %{
      label: "Pushed back",
      status: :stopped,
      text: pushed_back_text(round, PushedBack.since(source, source.order.root_item_id)),
      mark: "Waiting for your amendment",
      mark_href: "#work-order-needs-you"
    })
  end

  defp add_push_back(steps, _root, _source), do: steps

  defp pushed_back_text(nil, _at), do: nil

  defp pushed_back_text(round, at) do
    "Round #{round.round} of #{round.rounds}" <>
      if(at, do: "\n" <> Calendar.strftime(at, "%b %-d, %H:%M UTC"), else: "")
  end

  defp position("accepted"), do: 5
  defp position("in_review"), do: 3
  defp position(state) when state in ["in_work", "paused"], do: 2
  defp position(_state), do: 1

  defp step(label, index, position) do
    %{label: label, status: status(index, position)}
  end

  defp status(index, position) when index < position, do: :done
  defp status(index, position) when index == position, do: :current
  defp status(_index, _position), do: :todo

  defp current(%{status: :current} = step, root, source) do
    step
    |> Map.put(:text, waiting(root, source))
    |> Map.put(:mark, mark(root, source))
    |> put_mark_href(root, source)
  end

  defp current(step, _root, _source), do: step

  defp stopped(step, %{state: "paused"} = root, source) do
    step
    |> Map.put(:status, :stopped)
    |> Map.put(:text, paused_text(Pause.paused_at(source, root.id)))
  end

  defp stopped(step, _root, _source), do: step

  defp paused_text(nil), do: "Paused, out of budget"

  defp paused_text(at),
    do: "Paused, out of budget\n" <> Calendar.strftime(at, "%b %-d, %H:%M UTC")

  defp put_mark_href(step, %{state: state}, %{open_customer_asks: [_ | _]})
       when state in ["in_handoff", "in_work"],
       do: Map.put(step, :mark_href, "#work-order-needs-you")

  defp put_mark_href(step, _root, _source), do: step

  defp asks_mark([]), do: false
  defp asks_mark([_]), do: "1 Ask waiting for your answer"
  defp asks_mark(asks), do: "#{length(asks)} Asks waiting for your answer"

  defp submitted_text(at, budget_nano),
    do: Calendar.strftime(at, "%b %-d, %H:%M UTC") <> "\n" <> Matara.Money.format(budget_nano)

  defp waiting(%{state: "in_handoff"} = root, source),
    do: "Waiting for the #{Map.get(source.station_names, root.station_id)} to commit"

  defp waiting(%{state: "in_review"} = root, source) do
    case Review.since(source, root.id) do
      nil -> "Waiting for your review"
      at -> Calendar.strftime(at, "%b %-d, %H:%M UTC") <> "\nWaiting for your review"
    end
  end

  defp waiting(%{state: "in_work"} = root, source),
    do:
      [attempt_line(root), work_items_line(root, source)]
      |> Enum.reject(&is_nil/1)
      |> join_lines()

  defp waiting(_root, _source), do: nil

  defp join_lines([]), do: nil
  defp join_lines(lines), do: Enum.join(lines, " · ")

  defp attempt_line(%{attempt: 2}), do: "Second attempt"
  defp attempt_line(%{attempt: 3}), do: "Third attempt"
  defp attempt_line(%{attempt: attempt}) when attempt > 3, do: "Attempt #{attempt}"
  defp attempt_line(_root), do: nil

  defp work_items_line(root, source) do
    children = Enum.filter(source.items, &(&1.parent_id == root.id))
    done = Enum.count(children, &(&1.state == "accepted"))
    in_work = Enum.count(children, &in_work?(&1, source))

    case children do
      [] -> nil
      _ -> done_text(done, length(children)) <> in_work_text(in_work)
    end
  end

  defp in_work?(item, source) do
    item.state == "in_work" and
      match?([_ | _], get_in(source.stretches, [item.id, :working]) || [])
  end

  defp done_text(done, total),
    do: "#{done} of #{total} Work #{if total == 1, do: "Item", else: "Items"} done"

  defp in_work_text(0), do: ""
  defp in_work_text(count), do: ", #{count} in work"

  defp mark(%{state: state} = root, source) when state in ["in_handoff", "in_work"] do
    [
      is_binary(root.held_kind) && "On hold",
      asks_mark(source.open_customer_asks)
    ]
    |> Enum.filter(& &1)
    |> case do
      [] -> nil
      marks -> Enum.join(marks, " · ")
    end
  end

  defp mark(_root, _source), do: nil

  defp add_send_back_round(steps, []), do: steps

  defp add_send_back_round(steps, sent_back) do
    List.update_at(steps, 3, &Map.put(&1, :edge, "round #{length(sent_back) + 1}"))
  end
end
