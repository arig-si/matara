defmodule Matara.Work.Events.WorkItemCreated do
  @enforce_keys [:work_order_id, :work_item_id, :station_id, :title, :request, :budget_nano]
  defstruct [
    :work_order_id,
    :work_item_id,
    :parent_id,
    :station_id,
    :title,
    :request,
    :acceptance,
    :profile,
    :budget_nano
  ]
end
