defmodule ACP2.SelectOption do
  @moduledoc false
  use Ecto.Schema

  import Ecto.Changeset

  @primary_key false
  embedded_schema do
    field :value, :string
    field :name, :string
  end

  def changeset(option, attrs) do
    option
    |> cast(attrs, [:value, :name])
    |> validate_required([:value, :name])
  end
end
