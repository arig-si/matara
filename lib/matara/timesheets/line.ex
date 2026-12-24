defmodule Matara.Timesheets.Line do
  @moduledoc false
  use Matara.Schema

  import Ecto.Changeset

  alias Matara.Timesheets.Timesheet

  schema "timesheet_lines" do
    field :kind, Ecto.Enum, values: [:turn, :workbench_wait]
    field :started_at, :utc_datetime_usec
    field :ended_at, :utc_datetime_usec
    field :reason, :string
    belongs_to :timesheet, Timesheet

    timestamps(type: :utc_datetime_usec)
  end

  def changeset(line, attrs) do
    line
    |> cast(attrs, [:kind, :started_at, :ended_at, :reason])
    |> validate_required([:kind, :started_at])
    |> validate_reason()
    |> unique_constraint(:kind, name: :timesheet_lines_open_index)
  end

  defp validate_reason(changeset) do
    if get_field(changeset, :kind) == :workbench_wait,
      do: validate_required(changeset, [:reason]),
      else: changeset
  end
end
