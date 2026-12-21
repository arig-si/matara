defmodule Matara.Execution.Workbench do
  @moduledoc "A Workbench Matara asked a Workbench Provider for, for one Work Item."
  use Ecto.Schema

  alias Matara.Ids

  @primary_key {:id, TypeID, prefix: Ids.workbench_prefix(), type: :uuid, autogenerate: false}
  schema "execution_workbenches" do
    field :work_item_id, TypeID, prefix: Ids.work_item_prefix(), type: :uuid
    field :provider_id, TypeID, prefix: Ids.workbench_provider_prefix(), type: :uuid
    field :offer, :string
    field :state, Ecto.Enum, values: [:creating, :ready, :failed]
    field :reference, :string
    field :message, :string

    timestamps(type: :utc_datetime_usec)
  end
end
