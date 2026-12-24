defmodule Matara.Timesheets.Turn do
  @moduledoc false
  use Matara.Schema

  import Ecto.Changeset

  alias Matara.Ids

  schema "timesheets_turns" do
    field :work_item_id, TypeID, prefix: Ids.work_item_prefix(), type: :uuid
    field :started_at, :utc_datetime_usec
    field :ended_at, :utc_datetime_usec
  end

  def changeset(turn, attrs) do
    turn
    |> cast(attrs, [:work_item_id, :started_at])
    |> validate_required([:work_item_id, :started_at])
    |> unique_constraint(:work_item_id, name: :timesheets_turns_open_index)
  end
end
