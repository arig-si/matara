defmodule Matara.WorkbenchProviders.FloorGrant do
  @moduledoc false
  use Matara.Schema

  import Ecto.Changeset

  schema "workbench_provider_grants" do
    field :workbench_provider_id, :binary_id
    field :floor_id, Ecto.UUID

    timestamps(type: :utc_datetime)
  end

  @doc false
  def changeset(floor_grant, attrs) do
    floor_grant
    |> cast(attrs, [:floor_id])
    |> validate_required([:floor_id])
    |> foreign_key_constraint(:floor_id)
    |> unique_constraint([:workbench_provider_id, :floor_id], error_key: :floor_id)
  end
end
