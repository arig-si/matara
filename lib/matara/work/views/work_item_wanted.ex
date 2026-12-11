defmodule Matara.Work.Views.WorkItemWanted do
  @moduledoc false
  use Ecto.Schema

  alias Matara.Work.Ids
  alias Matara.Work.WorkItemState

  @primary_key {:id, TypeID, prefix: Ids.work_item_prefix(), type: :uuid}
  schema "work_item_wanted" do
    field :work_order_id, TypeID, prefix: Ids.work_order_prefix(), type: :uuid
    field :parent_id, TypeID, prefix: Ids.work_item_prefix(), type: :uuid
    field :state, Ecto.Enum, values: WorkItemState.values()
    field :paused_above, :boolean, default: false
    field :value, :string
    field :ask_id, TypeID, prefix: Ids.ask_prefix(), type: :uuid
    field :reason, :string
    field :since, :utc_datetime_usec
  end

  def wanted(%__MODULE__{} = row) do
    %{
      "value" => row.value,
      "ask_id" => row.ask_id && to_string(row.ask_id),
      "reason" => row.reason,
      "since" => DateTime.to_iso8601(row.since)
    }
  end
end
