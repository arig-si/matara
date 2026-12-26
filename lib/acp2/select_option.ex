defmodule ACP2.SelectOption do
  @moduledoc false
  use Ecto.Schema

  import Ecto.Changeset

  alias ACP2.Wire

  @primary_key false
  embedded_schema do
    field :value, :string
    field :name, :string
  end

  def changeset(option, wire) do
    option
    |> Wire.cast(wire, [:value, :name])
    |> validate_required([:value, :name])
  end
end
