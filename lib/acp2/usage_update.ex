defmodule ACP2.UsageUpdate do
  @moduledoc false
  use Ecto.Schema

  alias ACP2.Cost
  alias ACP2.Wire

  @primary_key false
  embedded_schema do
    embeds_one :cost, Cost
  end

  def changeset(update, wire) do
    update
    |> Wire.cast(wire, [])
    |> Wire.cast_readable_embed(:cost)
  end
end
