defmodule Matara.Timesheets.WorkbenchWait do
  @moduledoc false
  use Matara.Schema

  import Ecto.Changeset

  alias Matara.Ids

  schema "timesheets_workbench_waits" do
    field :work_item_id, TypeID, prefix: Ids.work_item_prefix(), type: :uuid
    field :reason, :string
    field :started_at, :utc_datetime_usec
    field :ended_at, :utc_datetime_usec
  end

  def changeset(wait, attrs) do
    wait
    |> cast(attrs, [:work_item_id, :reason, :started_at])
    |> validate_required([:work_item_id, :reason, :started_at])
    |> unique_constraint(:work_item_id, name: :timesheets_workbench_waits_open_index)
  end
end
