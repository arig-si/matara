defmodule Matara.Execution.Waker do
  @moduledoc "Wakes an agent session when Work says its Work Item has new entries or has ended."

  alias Matara.Execution.WorkerScope
  alias Matara.Work

  @attempts 20
  @wait 250

  def start_link(session, work_item_id), do: spawn_link(fn -> run(session, work_item_id) end)

  defp run(session, work_item_id) do
    status = subscribe(work_item_id, @attempts)
    send(session, {:waker, self(), status})
    if status == :ok, do: listen(session)
  end

  defp subscribe(work_item_id, attempts) do
    with :ok <- Work.subscribe_inbox(WorkerScope.scope(work_item_id), work_item_id),
         :ok <- Work.subscribe_work_item_ended(work_item_id) do
      :ok
    else
      _failed when attempts > 1 ->
        Process.sleep(@wait)
        subscribe(work_item_id, attempts - 1)

      _failed ->
        :error
    end
  end

  defp listen(session) do
    receive do
      {:work_item_inbox, _id} -> send(session, :wake_acp)
      {:work_item_ended, _id} -> send(session, :wake_acp)
    end

    listen(session)
  end
end
