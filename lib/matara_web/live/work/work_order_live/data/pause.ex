defmodule MataraWeb.Work.WorkOrderLive.Data.Pause do
  @moduledoc false

  def paused_at(source, item_id) do
    source.stretches
    |> Map.get(item_id, %{states: []})
    |> Map.fetch!(:states)
    |> Enum.find_value(fn
      %{state: "paused", to: nil, from: from} -> from
      _stretch -> nil
    end)
  end
end
