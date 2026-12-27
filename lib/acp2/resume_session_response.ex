defmodule ACP2.ResumeSessionResponse do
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
    |> Wire.cast_readable_embed(:config_options)
  end
end
