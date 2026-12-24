defmodule Matara.Timesheets.Timesheet do
  @moduledoc false
  use Matara.Schema

  alias Matara.Ids
  alias Matara.Timesheets.Line

  schema "timesheets" do
    field :work_order_id, TypeID, prefix: Ids.work_order_prefix(), type: :uuid
    field :work_item_id, TypeID, prefix: Ids.work_item_prefix(), type: :uuid
    field :version, :integer, default: 0
    has_many :lines, Line, preload_order: [:started_at, :id]

    timestamps(type: :utc_datetime_usec, updated_at: false)
  end
end
