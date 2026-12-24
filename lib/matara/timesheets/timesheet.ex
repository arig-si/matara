defmodule Matara.Timesheets.Timesheet do
  @moduledoc false
  use Matara.Schema

  import Ecto.Changeset

  alias Matara.Ids
  alias Matara.Timesheets.Line

  schema "timesheets" do
    field :work_order_id, TypeID, prefix: Ids.work_order_prefix(), type: :uuid
    field :work_item_id, TypeID, prefix: Ids.work_item_prefix(), type: :uuid
    field :version, :integer
    has_many :lines, Line, preload_order: [:started_at, :id]

    timestamps(type: :utc_datetime_usec, updated_at: false)
  end

  def changeset(timesheet, attrs) do
    timesheet
    |> cast(attrs, [:work_order_id, :work_item_id])
    |> validate_required([:work_order_id, :work_item_id])
    |> unique_constraint(:work_item_id)
  end
end
