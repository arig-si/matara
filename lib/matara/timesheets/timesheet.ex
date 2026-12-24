defmodule Matara.Timesheets.Timesheet do
  @moduledoc false
  use Ecto.Schema

  import Ecto.Changeset

  alias Matara.Ids
  alias Matara.Timesheets.Line

  @primary_key {:work_item_id, TypeID, prefix: Ids.work_item_prefix(), type: :uuid,
                autogenerate: false}
  schema "timesheets" do
    embeds_many :lines, Line

    timestamps(type: :utc_datetime_usec)
  end

  def changeset(timesheet, attrs) do
    timesheet
    |> cast(attrs, [:work_item_id])
    |> validate_required([:work_item_id])
  end

  def start_line(timesheet, %{kind: kind, started_at: at} = attrs) do
    if goes_on?(timesheet, attrs),
      do: change(timesheet),
      else:
        put_embed(
          change(timesheet),
          :lines,
          end_open(timesheet, kind, at) ++ [Line.changeset(%Line{}, attrs)]
        )
  end

  def end_line(timesheet, kind, at),
    do: timesheet |> change() |> put_embed(:lines, end_open(timesheet, kind, at))

  defp goes_on?(timesheet, %{kind: :workbench_wait, reason: reason}),
    do: Enum.any?(timesheet.lines, &(open?(&1, :workbench_wait) and &1.reason == reason))

  defp goes_on?(_timesheet, _attrs), do: false

  defp end_open(timesheet, kind, at) do
    for line <- timesheet.lines,
        do: Line.changeset(line, if(open?(line, kind), do: %{ended_at: at}, else: %{}))
  end

  defp open?(line, kind), do: line.kind == kind and is_nil(line.ended_at)
end
