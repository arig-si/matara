defmodule MataraWeb.CustomerMcp.Trouble do
  @moduledoc false

  alias Matara.Work

  def page(scope, order_id, page) do
    with {:ok, page} <- Work.list_troubled_work_items(scope, order_id, page) do
      {:ok, %{page | data: Enum.map(page.data, &finding/1)}}
    end
  end

  defp finding(%{runner: runner} = item) do
    %{
      work_item_id: to_string(item.id),
      station_id: item.station_id,
      title: item.title,
      state: item.state,
      findings:
        Enum.map(item.blockers, &blocker/1) ++
          Enum.reject([actual(runner.actual), silence(runner)], &is_nil/1)
    }
  end

  defp blocker(blocker) do
    %{
      kind: "blocker",
      blocker_id: to_string(blocker.id),
      reason: blocker.reason,
      detail: blocker.detail,
      since: blocker.raised_at
    }
  end

  defp actual(%{"value" => "crashed"} = actual),
    do: actual |> Map.take(~w(crashes reason since run)) |> Map.put("kind", "crashed")

  defp actual(%{"value" => "waiting"} = actual),
    do: actual |> Map.take(~w(waiting_for reason since run)) |> Map.put("kind", "waiting")

  defp actual(_), do: nil

  defp silence(%{silences: silences}) when silences in [nil, 0], do: nil

  defp silence(runner) do
    heard_at = runner.heard && runner.heard["at"]

    %{
      "kind" => "not_responding",
      "since" => heard_at,
      "run" => runner.run,
      "heard_at" => heard_at
    }
  end
end
