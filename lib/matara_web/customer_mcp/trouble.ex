defmodule MataraWeb.CustomerMcp.Trouble do
  @moduledoc false

  alias Matara.CrossContext

  def page(scope, order_id, page) do
    with {:ok, page} <- CrossContext.list_troubled_items(scope, order_id, page) do
      {:ok, %{page | data: Enum.map(page.data, &finding/1)}}
    end
  end

  defp finding(%{run: run} = item) do
    %{
      work_item_id: to_string(item.id),
      station_id: item.station_id,
      title: item.title,
      state: item.state,
      findings:
        Enum.map(item.blockers, &blocker/1) ++
          Enum.reject([run_state(run && run.state), not_responding(run)], &is_nil/1)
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

  defp run_state(%{"value" => "crashed"} = state),
    do: state |> Map.take(~w(crashes reason since run)) |> Map.put("kind", "crashed")

  defp run_state(%{"value" => "waiting"} = state),
    do: state |> Map.take(~w(waiting_for reason since run)) |> Map.put("kind", "waiting")

  defp run_state(_), do: nil

  defp not_responding(nil), do: nil
  defp not_responding(%{not_responding_count: count}) when count in [nil, 0], do: nil

  defp not_responding(run) do
    heard_at = run.heard && run.heard["at"]

    %{
      "kind" => "not_responding",
      "since" => heard_at,
      "run" => run.run,
      "heard_at" => heard_at
    }
  end
end
