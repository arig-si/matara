defmodule Matara.Work.Events.WorkOrderCreated do
  @enforce_keys [:work_order_id, :floor_id, :revision_id]
  defstruct [:work_order_id, :floor_id, :revision_id, :customer_id, :due_on]
end
