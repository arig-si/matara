defmodule MataraWeb.CustomerMcp.Trouble do
  @moduledoc false

  alias Matara.Work.Evented

  def page(scope, order_id, page) do
    with {:ok, page} <- Evented.list_troubled_work_items(scope, order_id, page) do
      {:ok, %{page | data: Enum.map(page.data, &finding/1)}}
    end
  end

  defp finding(%{runner: runner} = item) do
    %{
      work_item_id: to_string(item.id),
      station_id: item.station_id,
      title: item.title,
      state: item.state,
      findings: Enum.reject([hold(runner), actual(runner.actual), silence(runner)], &is_nil/1)
    }
  end

  defp hold(%{held: nil}), do: nil

  defp hold(%{held: held, held_detail: detail, wanted: wanted}) do
    held_kind = to_string(held)
    same_hold? = wanted.reason == "held_" <> held_kind

    %{
      kind: "hold",
      held_kind: held_kind,
      held_detail: detail || if(same_hold?, do: wanted.detail),
      since: if(same_hold?, do: wanted.since)
    }
  end

  defp actual(%{"value" => "crashed"} = actual),
    do: actual |> Map.take(~w(crashes reason since run)) |> Map.put("kind", "crashed")

  defp actual(%{"value" => "waiting"} = actual),
    do: actual |> Map.take(~w(waiting_for reason since run)) |> Map.put("kind", "waiting")

  defp actual(_), do: nil

  defp silence(%{silences: 0}), do: nil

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
