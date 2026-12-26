defmodule ACP2.Implementation do
  @moduledoc false
  use Ecto.Schema

  import Ecto.Changeset

  alias ACP2.Wire

  @primary_key false
  embedded_schema do
    field :name, :string
    field :version, :string
  end

  def changeset(implementation, wire) do
    implementation
    |> Wire.cast(wire, [:name, :version])
    |> validate_required([:name, :version])
  end
end
