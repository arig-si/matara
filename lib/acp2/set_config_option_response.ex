defmodule ACP2.SetConfigOptionResponse do
  @moduledoc false
  use Ecto.Schema

  alias ACP2.ConfigOption
  alias ACP2.Wire

  @primary_key false
  embedded_schema do
    embeds_many :config_options, ConfigOption
  end

  def changeset(response, wire) do
    response
    |> Wire.cast(wire, [])
    |> Wire.validate_list(:config_options)
    |> Wire.cast_readable_embed(:config_options)
  end
end
