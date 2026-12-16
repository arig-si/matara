defmodule Matara.WorkbenchProviders.WorkbenchProvider do
  @moduledoc false
  use Matara.Schema

  import Ecto.Changeset

  alias Matara.Text
  alias Matara.WorkbenchProviders.FloorGrant

  schema "workbench_providers" do
    field :name, :string
    has_many :floor_grants, FloorGrant, on_replace: :delete
  end

  def changeset(provider, attrs) do
    provider
    |> cast(attrs, [:name])
    |> validate_required(:name)
    |> Text.validate(:name, 200, :nonempty_string)
    |> unique_constraint(:name)
    |> cast_assoc(:floor_grants)
  end
end
