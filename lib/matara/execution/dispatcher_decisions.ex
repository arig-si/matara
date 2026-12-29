defmodule Matara.Execution.DispatcherDecisions do
  @moduledoc "What the Dispatcher does with the answers of its reads and resyncs, as pure decisions."

  def waiting_to_forget(waiting_ids, resynced_ids),
    do: Enum.reject(waiting_ids, &(&1 in resynced_ids))

  def to_prepare(resynced_ids, recently_closed, registered?),
    do: Enum.reject(resynced_ids, &(registered?.(&1) or is_map_key(recently_closed, &1)))

  def recent(closed, now, window), do: Map.filter(closed, fn {_id, at} -> now - at < window end)
end
