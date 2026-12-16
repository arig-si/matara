defmodule Matara.WorkbenchProviders.FloorGrant do
  @moduledoc false
  use Ecto.Schema

  import Ecto.Changeset

  @primary_key false
  schema "workbench_provider_grants" do
    field :workbench_provider_id, Ecto.UUID, primary_key: true
    field :floor_id, Ecto.UUID, primary_key: true
  end

  def changeset(floor_grant, attrs) do
    floor_grant
    |> cast(attrs, [:floor_id])
    |> validate_required(:floor_id)
    |> foreign_key_constraint(:floor_id)
    |> unique_constraint(:floor_id, name: :workbench_provider_grants_pkey)
  end
end
