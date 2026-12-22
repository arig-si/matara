defmodule Matara.WorkbenchProviders.Events do
  @moduledoc false

  @all_topic "workbench-provider-events"

  def subscribe(id), do: Phoenix.PubSub.subscribe(Matara.PubSub, topic(id))
  def subscribe_to_all, do: Phoenix.PubSub.subscribe(Matara.PubSub, @all_topic)

  def subscribe_to_agent(id, workbench_id),
    do: Phoenix.PubSub.subscribe(Matara.PubSub, agent_topic(id, workbench_id))

  def publish(id, {:client_message, workbench_id, _seq, _message} = event),
    do: broadcast(agent_topic(id, workbench_id), id, event)

  def publish(id, {:messages_ack, workbench_id, _last_received} = event),
    do: broadcast(agent_topic(id, workbench_id), id, event)

  def publish(id, {:agent_exited, workbench_id, _code} = event),
    do: broadcast(agent_topic(id, workbench_id), id, event)

  def publish(id, {:workbench_changed, %{id: workbench_id}} = event),
    do: broadcast(agent_topic(id, workbench_id), id, event)

  def publish(id, event) do
    broadcast(topic(id), id, event)
    broadcast(@all_topic, id, event)
  end

  defp broadcast(topic, id, event),
    do: Phoenix.PubSub.broadcast(Matara.PubSub, topic, {:workbench_provider, id, event})

  defp topic(id), do: "#{@all_topic}:#{id}"
  defp agent_topic(id, workbench_id), do: "#{@all_topic}:#{id}:agent:#{workbench_id}"
end
