defmodule MataraWeb.WorkOrderPage.Slice.Progress do
  @moduledoc false

  @path [
    {:submitted, "Submitted"},
    {:committed, "Committed"},
    {:in_work, "In work"},
    {:delivered, "Delivered"},
    {:accepted, "Accepted"}
  ]

  def build(%{order: order, items: items} = source) do
    root = Enum.find(items, &(&1.id == order.root_item_id))
    submitted = %{at: hd(source.events).at, budget_nano: order.budget_nano}
    sent_back = length(Map.get(source.send_backs, root.id, []))

    steps =
      if root.state == "cancelled",
        do: cancelled_steps(submitted),
        else: open_steps(position(root.state), submitted)

    %{steps: steps |> mark(root, source) |> link_edges(sent_back)}
  end

  defp position("accepted"), do: 5
  defp position("in_review"), do: 4
  defp position(state) when state in ["in_work", "paused"], do: 2
  defp position(_state), do: 1

  defp open_steps(position, submitted) do
    @path
    |> Enum.with_index()
    |> Enum.map(fn {{key, name}, index} ->
      step(key, name, status(index, position), fact(key, submitted))
    end)
  end

  defp cancelled_steps(submitted) do
    [
      step(:submitted, "Submitted", :done, fact(:submitted, submitted)),
      step(:cancelled, "Cancelled", :cancelled, nil)
    ]
  end

  defp step(key, name, status, fact),
    do: %{
      key: key,
      name: name,
      status: status,
      fact: fact,
      marks: [],
      waiting: nil,
      edge: nil,
      edge_status: nil
    }

  defp status(index, position) when index < position, do: :done
  defp status(index, position) when index == position, do: :current
  defp status(_index, _position), do: :todo

  defp fact(:submitted, submitted), do: submitted
  defp fact(_key, _submitted), do: nil

  defp mark(steps, root, source) do
    marks = marks(root, source)
    waiting = waiting(root, source)

    Enum.map(
      steps,
      &if(&1.status == :current, do: %{&1 | marks: marks, waiting: waiting}, else: &1)
    )
  end

  defp waiting(%{state: "in_handoff"} = root, source),
    do: "Waiting for the #{Map.get(source.station_names, root.station_id)} to commit"

  defp waiting(%{state: "in_review"}, _source), do: "Waiting for you to accept or send back"
  defp waiting(_root, _source), do: nil

  defp marks(%{state: "paused"}, _source), do: ["Paused: out of budget"]
  defp marks(%{state: "pushed_back"}, _source), do: ["Waiting for your amendment"]

  defp marks(%{state: state} = root, source) when state in ["in_handoff", "in_work"] do
    hold = if is_binary(root.held_kind), do: ["On hold"], else: []
    asks = if source.open_customer_asks == [], do: [], else: ["Waiting for your answer"]
    hold ++ asks
  end

  defp marks(_root, _source), do: []

  defp link_edges(steps, sent_back) do
    steps
    |> Enum.with_index()
    |> Enum.map(fn {step, index} ->
      case Enum.at(steps, index + 1) do
        nil -> step
        next -> %{step | edge: edge(step.key, sent_back), edge_status: edge_status(next.status)}
      end
    end)
  end

  defp edge_status(:todo), do: :todo
  defp edge_status(_status), do: :done

  defp edge(:in_work, sent_back) when sent_back > 0, do: "round #{sent_back + 1}"
  defp edge(_key, _sent_back), do: nil
end
