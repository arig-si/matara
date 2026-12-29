defmodule Matara.Execution.WorkItemEvents do
  @moduledoc "What happens to the Workbench, the Harness and the Session of a Work Item, published as `{:execution_work_item, work_item_id, event}` on the topic of that Work Item."

  def subscribe(work_item_id), do: Phoenix.PubSub.subscribe(Matara.PubSub, topic(work_item_id))

  def unsubscribe(work_item_id),
    do: Phoenix.PubSub.unsubscribe(Matara.PubSub, topic(work_item_id))

  def publish(work_item_id, event) do
    work_item_id = to_string(work_item_id)

    Phoenix.PubSub.broadcast(
      Matara.PubSub,
      topic(work_item_id),
      {:execution_work_item, work_item_id, event}
    )
  end

  defp topic(work_item_id), do: "execution_work_item:#{work_item_id}"
end
