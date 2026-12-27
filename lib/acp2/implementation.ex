defmodule ACP2.Implementation do
  @moduledoc false
  use Ecto.Schema

  import Ecto.Changeset

  @primary_key false
  embedded_schema do
    field :name, :string
    field :version, :string
  end

  def changeset(implementation, attrs) do
    implementation
    |> cast(attrs, [:name, :version])
    |> validate_required([:name, :version])
  end
end
