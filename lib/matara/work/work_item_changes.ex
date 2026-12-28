defmodule Matara.Work.WorkItemChanges do
  @moduledoc false

  def subscribe(work_item_id), do: Phoenix.PubSub.subscribe(Matara.PubSub, topic(work_item_id))

  def publish(work_item_id) do
    Phoenix.PubSub.broadcast(
      Matara.PubSub,
      topic(work_item_id),
      {:work_item_changed, work_item_id}
    )
  end

  defp topic(work_item_id), do: "work_item_changes:#{work_item_id}"
end
