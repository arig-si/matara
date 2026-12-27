defmodule ACP2.Capabilities do
  @moduledoc false
  use Ecto.Schema

  alias ACP2.SessionCapabilities
  alias ACP2.Wire

  @primary_key false
  embedded_schema do
    embeds_one :session, SessionCapabilities
  end

  def changeset(capabilities, wire) do
    capabilities
    |> Wire.cast(wire, [])
    |> Wire.cast_readable_embed(:session)
  end
end
