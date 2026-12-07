defmodule MataraWeb.Dev.OrderTimelineFixtures do
  @moduledoc false

  @path Application.app_dir(:matara, "priv/dev/order_timelines.json")
  @external_resource @path
  @raw @path |> File.read!() |> Jason.decode!()
  @names %{
    "01a23623-bbba-7ef7-bfcd-c3bbb4acffb6" => "Investor Deck Floor",
    "01a23864-6117-787b-84e4-bfbf6fa98d52" => "Product Development Floor"
  }

  def all do
    for {id, order} <- @raw do
      %{id: id, floor: Map.get(@names, id, "Floor"), timeline: timeline(order)}
    end
    |> Enum.sort_by(& &1.timeline.started_at, NaiveDateTime)
  end

  defp timeline(order) do
    %{
      started_at: NaiveDateTime.from_iso8601!(order["t0"]),
      duration: order["dur"],
      rows: Enum.map(order["rows"], &row/1)
    }
  end

  defp row(row) do
    %{
      id: row["id"],
      title: row["title"],
      station: row["station"],
      root?: row["root"],
      spent_nano: round(row["own"] * 1_000_000_000),
      states: for([state, from, to] <- row["states"], do: %{state: state, from: from, to: to}),
      working: for([from, to] <- row["work"], do: %{from: from, to: to}),
      marks: Enum.flat_map(row["marks"], &mark/1),
      ended: ended(row["final"])
    }
  end

  defp ended("accepted"), do: :accepted
  defp ended("cancelled"), do: :cancelled
  defp ended(_), do: nil

  defp mark(%{"k" => "ask_asked", "to" => "user"} = m), do: [mark(m, :ask_to_customer)]
  defp mark(%{"k" => "ask_asked"} = m), do: [mark(m, :ask_between_stations)]
  defp mark(%{"k" => "rejected"} = m), do: [mark(m, :send_back)]
  defp mark(_), do: []

  defp mark(m, kind), do: %{kind: kind, at: m["t"], by: m["by"], text: m["txt"]}
end
