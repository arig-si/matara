defmodule Matara.WorkbenchProviders.Events do
  @moduledoc false

  @all_topic "workbench-provider-events"

  def subscribe(id), do: Phoenix.PubSub.subscribe(Matara.PubSub, topic(id))
  def subscribe_to_all, do: Phoenix.PubSub.subscribe(Matara.PubSub, @all_topic)

  def publish(id, event) do
    message = {:workbench_provider, id, event}
    Phoenix.PubSub.broadcast(Matara.PubSub, topic(id), message)
    Phoenix.PubSub.broadcast(Matara.PubSub, @all_topic, message)
  end

  defp topic(id), do: "#{@all_topic}:#{id}"
end
