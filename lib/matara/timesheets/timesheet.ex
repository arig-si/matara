defmodule Matara.Timesheets.Timesheet do
  @moduledoc false
  use Matara.Schema

  import Ecto.Changeset

  alias Matara.Ids
  alias Matara.Timesheets.Line

  schema "timesheets" do
    field :work_item_id, TypeID, prefix: Ids.work_item_prefix(), type: :uuid
    field :version, :integer, default: 0
    has_many :lines, Line, preload_order: [:started_at, :id]

    timestamps(type: :utc_datetime_usec, updated_at: false)
  end

  def changeset(timesheet, attrs) do
    timesheet
    |> cast(attrs, [:work_item_id])
    |> validate_required([:work_item_id])
    |> unique_constraint(:work_item_id)
  end

  def first_version(work_item_id),
    do: changeset(%__MODULE__{version: 1}, %{work_item_id: work_item_id})

  def empty(work_item_id),
    do: apply_changes(changeset(%__MODULE__{lines: []}, %{work_item_id: work_item_id}))
end
