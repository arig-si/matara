defmodule Matara.Timesheets.Timesheet do
  @moduledoc false

  @enforce_keys [:work_item_id]
  defstruct [:work_item_id, turns: [], workbench_waits: []]
end
