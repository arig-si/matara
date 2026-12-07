defmodule Matara.Work.Views.WorkItemWanted do
  @moduledoc """
  What the platform wants of the runner of a Work Item, one row per Work Item,
  written by `Matara.Work.Evented.WantedProjection` as
  `Matara.Work.Evented.Wanted` decides it.

  `value`, `ask_id`, `reason`, `detail` and `since` are what is wanted, and
  `run` is the Run its Runner decided on. The other fields are what the
  decision is made from: the Work Item's `state`, whether a Work Item above it
  is paused, `paused_above`, and its Runner's `hold`.
  """
  use Ecto.Schema

  alias Matara.Work.{Ids, WorkItemState}

  @primary_key {:id, TypeID, prefix: Ids.work_item_prefix(), type: :uuid}
  schema "work_item_wanted" do
    field :work_order_id, TypeID, prefix: Ids.work_order_prefix(), type: :uuid
    field :parent_id, TypeID, prefix: Ids.work_item_prefix(), type: :uuid
    field :state, Ecto.Enum, values: WorkItemState.values()
    field :paused_above, :boolean, default: false
    field :hold, Ecto.Enum, values: [:gave_up, :crashes, :not_responding, :image_incompatible]
    field :hold_detail, :string
    field :run, :integer, default: 0
    field :value, :string
    field :ask_id, TypeID, prefix: Ids.ask_prefix(), type: :uuid
    field :reason, :string
    field :detail, :string
    field :since, :utc_datetime_usec
  end

  def wanted(%__MODULE__{} = row) do
    %{
      "value" => row.value,
      "ask_id" => row.ask_id && to_string(row.ask_id),
      "reason" => row.reason,
      "detail" => row.detail,
      "since" => DateTime.to_iso8601(row.since),
      "run" => row.run
    }
  end
end
