defmodule Matara.Work.Events.WorkOrderSubmitted do
  @enforce_keys [:work_order_id, :submitted_by_user_id, :root_work_item_id]
  defstruct [:work_order_id, :submitted_by_user_id, :root_work_item_id]
end
