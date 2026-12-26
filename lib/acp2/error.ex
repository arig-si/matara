defmodule ACP2.Error do
  @moduledoc false
  use Ecto.Schema

  import Ecto.Changeset

  alias ACP2.Wire

  @primary_key false
  embedded_schema do
    field :code, :integer
    field :message, :string
    field :data, ACP2.JsonValue
  end

  def parse(wire) do
    %__MODULE__{}
    |> Wire.cast(wire, [:code, :message, :data])
    |> validate_required([:code, :message])
    |> apply_action(:parse)
  end
end
