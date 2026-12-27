defmodule ACP2.Cost do
  @moduledoc false
  use Ecto.Schema

  import Ecto.Changeset

  @primary_key false
  embedded_schema do
    field :amount, :float
    field :currency, :string
  end

  def changeset(cost, attrs) do
    cost
    |> cast(attrs, [:amount, :currency])
    |> validate_required([:amount, :currency])
  end
end
