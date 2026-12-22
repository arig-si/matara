defmodule Matara.Execution.DispatcherDecisions do
  @moduledoc "What the Dispatcher does with the answers of its reads and resyncs, as pure decisions."

  def read_finished(true, _result), do: :read_again
  def read_finished(false, result), do: {:use, result}

  def waiting_to_forget(waiting_ids, resynced_ids),
    do: Enum.reject(waiting_ids, &(&1 in resynced_ids))

  def to_prepare(resynced_ids, closed, now, window, registered?) do
    Enum.reject(resynced_ids, fn id ->
      registered?.(id) or recently_closed?(closed, id, now, window)
    end)
  end

  def recent(closed, now, window), do: Map.filter(closed, fn {_id, at} -> now - at < window end)

  def launch_failed(_reason), do: :back_off

  defp recently_closed?(closed, id, now, window) do
    case closed do
      %{^id => at} -> now - at < window
      _none -> false
    end
  end
end
