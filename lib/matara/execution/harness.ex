defmodule Matara.Execution.Harness do
  @moduledoc "A Harness started in a Workbench for one Work Item, with the one session that runs in it. It lasts until that session is lost."
  use Ecto.Schema

  import Ecto.Changeset

  alias Matara.Ids

  @primary_key {:id, TypeID, prefix: Ids.harness_prefix(), type: :uuid, autogenerate: false}
  schema "execution_harnesses" do
    field :work_item_id, TypeID, prefix: Ids.work_item_prefix(), type: :uuid
    field :workbench_id, TypeID, prefix: Ids.workbench_prefix(), type: :uuid
    field :instructions, :string
    field :prompt, :string
    field :version, :integer, default: 0
    field :lost_at, :utc_datetime_usec

    timestamps(type: :utc_datetime_usec)
  end

  def changeset(harness, attrs) do
    harness
    |> cast(attrs, [:id, :work_item_id, :workbench_id])
    |> validate_required([:id, :work_item_id, :workbench_id])
    |> unique_constraint(:work_item_id)
  end
end
