defmodule Matara.Timesheets.Events do
  @moduledoc "Tells that a Timesheet changed, as `{:updated, timesheet}` on the topic of its Work Order. The Timesheet comes without its Lines."

  def subscribe(work_order_id), do: Phoenix.PubSub.subscribe(Matara.PubSub, topic(work_order_id))

  def publish(timesheet),
    do:
      Phoenix.PubSub.broadcast(
        Matara.PubSub,
        topic(timesheet.work_order_id),
        {:updated, timesheet}
      )

  defp topic(work_order_id), do: "timesheets:#{work_order_id}"
end
