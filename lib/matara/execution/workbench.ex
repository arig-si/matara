defmodule Matara.Execution.Workbench do
  @moduledoc "A Workbench Matara asked a Workbench Provider for, for one session."
  use Ecto.Schema

  import Ecto.Changeset

  alias Matara.Ids

  @primary_key {:id, TypeID, prefix: Ids.workbench_prefix(), type: :uuid, autogenerate: false}
  schema "execution_workbenches" do
    field :session_id, TypeID, prefix: Ids.session_prefix(), type: :uuid
    field :provider_id, TypeID, prefix: Ids.workbench_provider_prefix(), type: :uuid
    field :offer, :string
    field :state, Ecto.Enum, values: [:creating, :ready, :failed]
    field :reference, :string
    field :message, :string
    field :access_token_id, Ecto.UUID
    field :setup_started_at, :utc_datetime_usec

    timestamps(type: :utc_datetime_usec)
  end

  def changeset(workbench, attrs) do
    workbench
    |> cast(attrs, [:id, :session_id, :provider_id, :offer, :state])
    |> validate_required([:id, :session_id, :provider_id, :offer, :state])
    |> unique_constraint(:session_id)
  end
end
