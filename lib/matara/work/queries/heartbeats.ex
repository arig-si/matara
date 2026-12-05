defmodule Matara.Work.Queries.Heartbeats do
  def subscribe_order_heartbeats(order_id),
    do: Phoenix.PubSub.subscribe(Matara.PubSub, order_heartbeat_topic(order_id))

  def runner_silent_after, do: Application.fetch_env!(:matara, :runner_silent_after_ms)

  def order_heartbeat_topic(order_id), do: "work-heartbeat:#{order_id}"
end
