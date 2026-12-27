defmodule ACP2.Error do
  @moduledoc false
  use Ecto.Schema

  import Ecto.Changeset

  @primary_key false
  embedded_schema do
    field :code, :integer
    field :message, :string
    field :data, ACP2.JsonValue
  end

  def changeset(error, attrs) do
    error
    |> cast(attrs, [:code, :message, :data])
    |> validate_required([:code, :message])
  end
end
