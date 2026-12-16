defmodule Matara.WorkbenchProviders.FloorGrant do
  @moduledoc false
  use Ecto.Schema

  import Ecto.Changeset

  alias Matara.Floors

  @primary_key false
  schema "workbench_provider_grants" do
    field :provider_id, Ecto.UUID, primary_key: true
    field :floor_id, Ecto.UUID, primary_key: true
  end

  def changeset(provider_id, floor_id) do
    %__MODULE__{}
    |> cast(%{provider_id: provider_id, floor_id: floor_id}, [:provider_id, :floor_id])
    |> validate_required([:provider_id, :floor_id])
    |> validate_change(:floor_id, fn field, id ->
      if Floors.floor_exists?(id), do: [], else: [{field, "does not exist"}]
    end)
    |> foreign_key_constraint(:provider_id)
    |> foreign_key_constraint(:floor_id)
  end
end
