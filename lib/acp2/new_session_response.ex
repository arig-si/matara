defmodule ACP2.NewSessionResponse do
  @moduledoc false
  use Ecto.Schema

  import Ecto.Changeset

  alias ACP2.ConfigOption
  alias ACP2.Wire

  @primary_key false
  embedded_schema do
    field :session_id, :string
    embeds_many :config_options, ConfigOption
  end

  def changeset(response, wire) do
    response
    |> Wire.cast(wire, [:session_id])
    |> validate_required([:session_id])
    |> Wire.cast_readable_embed(:config_options)
  end
end
