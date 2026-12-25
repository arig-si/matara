defmodule Matara.Planning.Events do
  @moduledoc "Tells that a Work Plan changed, as `{:updated, work_plan}` on the topic of its Work Order. The Work Plan comes without its Work Parts."

  def subscribe(work_order), do: Phoenix.PubSub.subscribe(Matara.PubSub, topic(work_order.id))

  def publish(work_plan),
    do:
      Phoenix.PubSub.broadcast(
        Matara.PubSub,
        topic(work_plan.work_order_id),
        {:updated, Ecto.reset_fields(work_plan, [:parts])}
      )

  defp topic(work_order_id), do: "work_plans:#{work_order_id}"
end
