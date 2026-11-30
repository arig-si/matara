defmodule Matara.Floors.Profile do
  use Matara.Schema
  import Ecto.Changeset
  import Matara.Floors.Configuration

  alias Matara.Text

  @primary_key {:id, Ecto.UUID, autogenerate: [version: 7]}
  embedded_schema do
    field :name, :string
    field :harness, :string
    field :model, :string
    field :when, :string
    field :effort, :string
    field :cost_hint, :string
    field :recommended, :boolean, default: false
    field :harness_settings, :map, default: %{}
  end

  def changeset(profile, attrs) do
    profile
    |> cast(attrs, __schema__(:fields) -- [:id], empty_values: [])
    |> validate_required([:name, :harness, :model, :when, :recommended])
    |> validate_key(:name)
    |> Text.validate(:harness, 64, :nonempty_string)
    |> Text.validate(:model, 200, :nonempty_string)
    |> Text.validate(:when, 500, :nonempty_string)
    |> Text.validate(:effort, 32)
    |> Text.validate(:cost_hint, 200)
    |> validate_object(:harness_settings)
  end
end
