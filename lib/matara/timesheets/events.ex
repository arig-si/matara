defmodule Matara.Timesheets.Events do
  @moduledoc "Tells that a Timesheet changed, as `{:updated, timesheet}` on the topic of its Work Item. The Timesheet comes without its Lines."

  def subscribe(work_item_id), do: Phoenix.PubSub.subscribe(Matara.PubSub, topic(work_item_id))

  def publish(timesheet),
    do:
      Phoenix.PubSub.broadcast(
        Matara.PubSub,
        topic(timesheet.work_item_id),
        {:updated, timesheet}
      )

  defp topic(work_item_id), do: "timesheet:#{work_item_id}"
end
