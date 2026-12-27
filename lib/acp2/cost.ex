defmodule ACP2.Cost do
  @moduledoc false
  use Ecto.Schema

  import Ecto.Changeset

  alias ACP2.Wire

  @primary_key false
  embedded_schema do
    field :amount, :float
    field :currency, :string
  end

  def changeset(cost, wire) do
    cost
    |> Wire.cast(wire, [:amount, :currency])
    |> validate_required([:amount, :currency])
  end
end
