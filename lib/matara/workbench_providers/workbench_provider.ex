defmodule Matara.WorkbenchProviders.WorkbenchProvider do
  @moduledoc false
  use Matara.Schema

  import Ecto.Changeset

  alias Matara.Text
  alias Matara.WorkbenchProviders.FloorGrant

  schema "wp_workbench_providers" do
    field :name, :string

    has_many :floor_grants, FloorGrant, on_replace: :delete

    timestamps(type: :utc_datetime)
  end

  @doc false
  def changeset(workbench_provider, attrs) do
    workbench_provider
    |> cast(attrs, [:name])
    |> validate_required([:name])
    |> Text.validate(:name, 200, :nonempty_string)
    |> unique_constraint(:name)
    |> cast_assoc(:floor_grants)
  end
end
